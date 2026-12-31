import Foundation
import os
#if canImport(UIKit)
import UIKit
#endif

/// Records, keeps and sends. One per app, on the main actor.
@MainActor
final class Engine {
    /// Sends a request and gives the HTTP status code.
    typealias Transport = @Sendable (URLRequest) async throws -> Int

    /// What tests replace.
    @MainActor
    struct Surroundings {
        var now: () -> Date = { Date() }
        var utcOffset: (Date) -> Int = { TimeZone.current.secondsFromGMT(for: $0) / 60 }
        var defaults: UserDefaults = .standard
        var file: QueueFile = .standard
        var cloud: CloudStore? = UbiquitousStore()
        var context: () -> Context = { .current }
        var transport: Transport = Engine.send
    }

    static let shared = Engine(Surroundings())
    static let choiceKey = "ownappanalytics.enabled"
    static let sessionTimeout: TimeInterval = 30 * 60
    static let retryDelays: [TimeInterval] = [60, 300, 900, 3_600]
    static let maxParameters = 5
    static let maxUserProperties = 3
    static let cloudPatience: Duration = .seconds(60)

    private let surroundings: Surroundings
    private let log = Logger(subsystem: "OwnAppAnalytics", category: "events")
    private var configuration: OwnAnalytics.Configuration?
    private(set) var identity: Identity
    /// Nil until the user agrees.
    private(set) var queue: Queue?
    private var userProperties: [String: String] = [:]

    private struct Screen { var token: UUID; var name: String }
    /// Screens on display, the front one last. Known even when nothing is recorded.
    private var screens: [Screen] = []
    private var recordedScreen: UUID?
    private var screenChange: Date?
    private let manualScreen = UUID()
    private var isForeground = false

    private var isSending = false
    private var sendAgain = false
    private var failures = 0
    private var nextAttempt = Date.distantPast
    private var isErasing = false
    private var erasureFailures = 0
    private var nextErasure = Date.distantPast
    private var timers: [String: Task<Void, Never>] = [:]
    /// Changes when everything is forgotten: an answer that arrives later is ignored.
    private var generation = 0

    init(_ surroundings: Surroundings) {
        self.surroundings = surroundings
        identity = Identity(defaults: surroundings.defaults, cloud: surroundings.cloud, now: surroundings.now)
    }

    private var now: Date { surroundings.now() }
    var choice: Bool? { surroundings.defaults.object(forKey: Self.choiceKey) as? Bool }

    // MARK: Start and agreement

    func configure(_ configuration: OwnAnalytics.Configuration) {
        guard self.configuration == nil else { return }
        self.configuration = configuration
        if !configuration.sharesUserWithICloud {
            identity = Identity(defaults: surroundings.defaults, cloud: nil, now: surroundings.now)
        }
        identity.start { [weak self] in self?.identityChanged() }
        if choice == true { open() } else { surroundings.file.remove() }
        Task { await sendErasures() }
        observeApplication()
        repeatTimer("interval", every: configuration.interval) { [weak self] in await self?.intervalPassed() }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != choice else { return }
        surroundings.defaults.set(enabled, forKey: Self.choiceKey)
        if enabled {
            if configuration != nil { open() }
        } else {
            close()
        }
    }

    /// Takes back what the last run left, then starts to record.
    private func open() {
        let context = surroundings.context()
        var queue = surroundings.file.read() ?? Queue(context: context)
        // Properties stay until they change; those set before the agreement are added.
        userProperties = queue.userProperties.merging(userProperties) { $1 }
        if queue.context != context || queue.userProperties != userProperties {
            queue.seal()
            queue.context = context
            queue.userProperties = userProperties
        }
        self.queue = queue
        // The app was closed by the system or crashed: the last known activity ends its last screen.
        if queue.stretch != nil { endStretch(at: queue.session?.lastActive ?? .distantPast) }
        guard identity.resolve() == .unchanged else { return forgetUser(everywhere: false) }
        if !identity.isSettled {
            repeatTimer("cloud", every: Self.cloudPatience, once: true) { [weak self] in
                self?.identity.settle()
                await self?.flush()
            }
        }
        // Only leftovers go at once: a launch alone is not worth a batch.
        if self.queue?.isEmpty == false { Task { await flush() } }
        if isForeground { beginStretch(at: now) }
        save()
    }

    private func close() {
        generation += 1
        queue = nil
        recordedScreen = nil
        timers.removeValue(forKey: "retry")?.cancel()
        timers.removeValue(forKey: "cloud")?.cancel()
        failures = 0
        nextAttempt = .distantPast
        surroundings.file.remove()
    }

    private func forgetUser(everywhere: Bool) {
        surroundings.defaults.set(false, forKey: Self.choiceKey)
        close()
        identity.forget(everywhere: everywhere)
    }

    private func identityChanged() {
        guard queue != nil else { return }
        guard identity.resolve() == .unchanged else { return forgetUser(everywhere: false) }
        Task { await flush() }
    }

    // MARK: Recording

    func logEvent(_ name: AnalyticsText, _ parameters: [AnalyticsText: AnalyticsText], at time: Date) {
        if name.value == "screen_view" {
            guard let screen = parameters["screen_name"] else { return log.error("screen_view needs a screen_name") }
            return showManualScreen(screen, at: time)
        }
        guard name.isName, !["session_start", "user_engagement"].contains(name.value) else {
            return log.error("Event ignored, name refused: \(name.value, privacy: .public)")
        }
        guard parameters.count <= Self.maxParameters, parameters.allSatisfy({ $0.key.isName && $0.value.isValue }) else {
            return log.error("Event ignored, parameters refused: \(name.value, privacy: .public)")
        }
        let params = Dictionary(uniqueKeysWithValues: parameters.map { ($0.key.value, $0.value.value) })
        record(name.value, at: time, params: params)
    }

    func setUserProperty(_ value: AnalyticsText?, forName name: AnalyticsText) {
        guard name.isName, value?.isValue ?? true else {
            return log.error("User property refused: \(name.value, privacy: .public)")
        }
        guard value == nil || userProperties[name.value] != nil || userProperties.count < Self.maxUserProperties else {
            return log.error("User property ignored, at most \(Self.maxUserProperties): \(name.value, privacy: .public)")
        }
        userProperties[name.value] = value?.value
        guard let queue, queue.userProperties != userProperties else { return }
        self.queue?.seal()
        self.queue?.userProperties = userProperties
        save()
    }

    private func record(_ name: String, at time: Date, seconds: Int? = nil, params: [String: String] = [:]) {
        guard queue != nil else { return }
        if queue?.session == nil { startSession(at: time) }
        guard let session = queue?.session else { return }
        let offset = surroundings.utcOffset(time), stamp = Int(time.timeIntervalSince1970)
        queue?.entries.append(.init(
            day: Self.day(stamp, utcOffset: offset), utcOffset: offset,
            event: Event(name: name, time: stamp, session: session.id, seconds: seconds, params: params.isEmpty ? nil : params)))
        if isForeground { queue?.session?.lastActive = max(session.lastActive, now) }
        save()
        log.debug("\(name, privacy: .public) \(params.description, privacy: .public) \(seconds ?? 0)s")
        if let configuration, (queue?.entries.count ?? 0) >= configuration.batchSize { Task { await flush() } }
    }

    private func startSession(at time: Date) {
        queue?.session = .init(id: String(UUID.text().prefix(8)), lastActive: time)
        record("session_start", at: time)
    }

    // MARK: Screens and time

    func screenAppeared(_ token: UUID, _ name: AnalyticsText) {
        guard name.isName else { return log.error("Screen ignored, name refused: \(name.value, privacy: .public)") }
        screens.removeAll { $0.token == token }
        screens.append(Screen(token: token, name: name.value))
        scheduleScreenUpdate(at: now)
    }

    func screenDisappeared(_ token: UUID) {
        screens.removeAll { $0.token == token }
        scheduleScreenUpdate(at: now)
    }

    private func showManualScreen(_ name: AnalyticsText, at time: Date) {
        if recordedScreen == manualScreen { recordedScreen = nil }
        screenAppeared(manualScreen, name)
    }

    /// One screen replaces another in several calls, in no fixed order: they are looked at together.
    private func scheduleScreenUpdate(at time: Date) {
        guard screenChange == nil else { return }
        screenChange = time
        Task { updateScreen() }
    }

    func updateScreen() {
        guard let time = screenChange else { return }
        screenChange = nil
        guard queue != nil, isForeground, screens.last?.token != recordedScreen else { return }
        endStretch(at: time)
        recordedScreen = screens.last?.token
        queue?.stretch = .init(screen: screens.last?.name, since: time, isNewView: !screens.isEmpty)
        save()
    }

    /// The app is in front of the user. A visit goes on when they were away for less than 30 minutes.
    private func beginStretch(at time: Date) {
        guard queue != nil else { return }
        let away = queue?.session.map { time.timeIntervalSince($0.lastActive) } ?? .infinity
        let isNewSession = away > Self.sessionTimeout || away < 0
        if isNewSession { startSession(at: time) }
        let screen = screens.last
        let isNewView = screen != nil && (isNewSession || screen?.token != recordedScreen)
        recordedScreen = screen?.token
        queue?.session?.lastActive = time
        queue?.stretch = .init(screen: screen?.name, since: time, isNewView: isNewView)
    }

    private func endStretch(at time: Date) {
        guard let stretch = queue?.stretch else { return }
        queue?.stretch = nil
        let seconds = Int(min(max(time.timeIntervalSince(stretch.since), 0), 86_400))
        let params = stretch.screen.map { ["screen_name": $0] } ?? [:]
        if stretch.isNewView {
            record("screen_view", at: stretch.since, seconds: seconds, params: params)
        } else if seconds > 0 {
            record("user_engagement", at: stretch.since, seconds: seconds, params: params)
        }
    }

    func enterForeground() {
        guard !isForeground else { return }
        isForeground = true
        updateScreen()
        beginStretch(at: now)
        save()
    }

    func enterBackground() {
        guard isForeground else { return }
        updateScreen()
        endStretch(at: now)
        queue?.session?.lastActive = now
        isForeground = false
        // The app may never run again: what this visit left must go now, without waiting for iCloud any longer.
        if queue != nil { identity.settle() }
        save()
    }

    /// A long time on one screen is reported in several parts.
    func intervalPassed() async {
        if isForeground, let stretch = queue?.stretch {
            endStretch(at: now)
            queue?.stretch = .init(screen: stretch.screen, since: now, isNewView: false)
            queue?.session?.lastActive = now
            save()
        }
        await flush()
        await sendErasures()
    }

    // MARK: Sending

    func flush() async {
        guard let configuration, queue != nil, identity.isSettled, now >= nextAttempt else { return }
        guard !isSending else { return sendAgain = true }
        isSending = true
        defer {
            isSending = false
            if !identity.erasures.isEmpty { Task { await sendErasures() } }
        }
        let generation = generation
        repeat {
            sendAgain = false
            queue?.prune(notBefore: Self.day(Int(now.timeIntervalSince1970) - Queue.keepDays * 86_400, utcOffset: 0))
            queue?.seal()
            save()
            while let sealed = queue?.outbox.first {
                let status = await deliver(sealed, configuration)
                guard generation == self.generation else { return }
                switch status {
                case 200..<300: failures = 0
                case 400, 413: log.error("Batch refused by the server (\(status)) and removed")
                case 410: return forgetUser(everywhere: true)
                default: return retryLater()
                }
                queue?.outbox.removeAll { $0.batch == sealed.batch }
                save()
            }
        } while sendAgain
    }

    private func deliver(_ sealed: Queue.Sealed, _ configuration: OwnAnalytics.Configuration) async -> Int {
        guard let install = queue?.install, let user = identity.user else { return 0 }
        let previous = identity.previousUser
        let batch = Batch(
            app: configuration.app, batch: sealed.batch, user: user, install: install, day: sealed.day,
            utcOffset: sealed.utcOffset, firstOfDay: sealed.firstOfDay ? true : nil, previousUser: previous,
            context: sealed.context, userProperties: sealed.userProperties.isEmpty ? nil : sealed.userProperties,
            events: sealed.events)
        identity.willSend()
        let generation = generation
        let status = await post(batch, to: "v1/batch", configuration)
        if generation == self.generation, let previous, (200..<300).contains(status) { identity.didReport(previousUser: previous) }
        return status
    }

    /// The HTTP status code, 0 without an answer.
    private func post(_ body: some Encodable, to path: String, _ configuration: OwnAnalytics.Configuration) async -> Int {
        do {
            var request = URLRequest(url: configuration.endpoint.appending(path: path), timeoutInterval: 30)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
            return try await surroundings.transport(configuration.prepare(request))
        } catch {
            return 0
        }
    }

    private func retryLater() {
        let delay = Self.retryDelay(after: failures)
        failures += 1
        nextAttempt = now.addingTimeInterval(delay)
        repeatTimer("retry", every: .seconds(delay), once: true) { [weak self] in await self?.flush() }
    }

    private static func retryDelay(after failures: Int) -> TimeInterval { retryDelays[min(failures, retryDelays.count - 1)] }

    /// Forgets the user at once, here and on the other devices of the account. The server is told as soon as it answers.
    func deleteData() {
        surroundings.defaults.set(false, forKey: Self.choiceKey)
        close()
        identity.requestErasure()
        Task { await sendErasures() }
    }

    func sendErasures() async {
        // After a batch on its way, which would otherwise arrive once the user is erased.
        guard let configuration, !isErasing, !isSending, now >= nextErasure else { return }
        isErasing = true
        defer { isErasing = false }
        while let user = identity.erasures.first {
            switch await post(Erasure(app: configuration.app, user: user), to: "v1/erase", configuration) {
            case 200..<300, 400:
                erasureFailures = 0
                identity.didErase(user)
            default:
                let delay = Self.retryDelay(after: erasureFailures)
                erasureFailures += 1
                nextErasure = now.addingTimeInterval(delay)
                return repeatTimer("erasure", every: .seconds(delay), once: true) { [weak self] in await self?.sendErasures() }
            }
        }
    }

    // MARK: Tools

    private func save() {
        guard let queue else { return }
        do { try surroundings.file.write(queue) } catch { log.error("Queue not saved: \(error.localizedDescription)") }
    }

    private func repeatTimer(_ name: String, every delay: Duration, once: Bool = false, _ action: @escaping @MainActor () async -> Void) {
        timers[name]?.cancel()
        timers[name] = Task {
            repeat {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await action()
            } while !once
        }
    }

    /// Local day, computed as the server does.
    static func day(_ time: Int, utcOffset: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let c = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(time + utcOffset * 60)))
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func observeApplication() {
        #if canImport(UIKit)
        let center = NotificationCenter.default
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.enterForeground() }
            }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.enterBackground()
                self.sendBeforeSuspension()
            }
        }
        // For an app that configures late. Later in the run loop: too early, the application does not exist yet.
        // Started in the background (location, notification), nobody is looking.
        Task { if UIApplication.shared.applicationState == .active { enterForeground() } }
        #endif
    }

    #if canImport(UIKit)
    /// Asks the system for a few seconds.
    private func sendBeforeSuspension() {
        var task = UIBackgroundTaskIdentifier.invalid
        let end = { @MainActor in
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated(end) }
        Task {
            await flush()
            await sendErasures()
            // Another call may already be sending: it takes the last events with it.
            while isSending, task != .invalid { try? await Task.sleep(for: .milliseconds(100)) }
            end()
        }
    }
    #endif

    /// No cookies, no cache, nothing kept between two requests.
    private static let network = URLSession(configuration: .ephemeral)

    static let send: Transport = { request in
        let (_, response) = try await network.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
}
