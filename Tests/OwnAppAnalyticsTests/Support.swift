import Foundation
import Testing
@testable import OwnAppAnalytics

@MainActor
final class FakeCloud: CloudStore {
    var value: SharedIdentity?
    var isAvailable = true
    private var listeners: [@MainActor () -> Void] = []

    func start(onChange: @escaping @MainActor () -> Void) -> Bool {
        listeners.append(onChange)
        return isAvailable
    }

    func arrive(_ value: SharedIdentity?) {
        self.value = value
        listeners.forEach { $0() }
    }
}

/// A device, its clock and its server.
@MainActor
final class Device {
    final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [(path: String, body: Data)] = []
        private var status = 200

        var answer: Int {
            get { lock.withLock { status } }
            set { lock.withLock { status = newValue } }
        }
        func receive(_ request: URLRequest) -> Int {
            lock.withLock {
                requests.append((request.url!.path, request.httpBody ?? Data()))
                return status
            }
        }
        var paths: [String] { lock.withLock { requests.map(\.path) } }
        var batches: [Batch] {
            lock.withLock { requests.filter { $0.path == "/v1/batch" }.compactMap { try? JSONDecoder().decode(Batch.self, from: $0.body) } }
        }
        var lastBody: Data { lock.withLock { requests.last?.body ?? Data() } }
    }

    /// Kept apart: the engine may still use it after the test.
    @MainActor
    final class World {
        /// 5 January 2027, 09:00 in Brussels.
        var now = Date(timeIntervalSince1970: 1_799_136_000)
        var context = Context(device: "iphone", model: "iPhone18,1", os: "27.3", version: "1.5 (39)", channel: "testflight",
                              language: "fr", country: "BE")
    }

    private let world = World()
    var now: Date { get { world.now } set { world.now = newValue } }
    var context: Context { get { world.context } set { world.context = newValue } }
    let server = Server()
    let cloud: FakeCloud
    let suite = "test-\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private(set) var engine: Engine!

    init(cloud: FakeCloud = FakeCloud()) {
        self.cloud = cloud
        cloud.isAvailable = true
        launch()
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// Starts the app. What a previous run left is still there.
    func launch(batchSize: Int = 20) {
        let server = server, world = world
        engine = Engine(.init(
            now: { world.now }, utcOffset: { _ in 60 }, defaults: UserDefaults(suiteName: suite)!,
            file: QueueFile(directory: directory), cloud: cloud, context: { world.context },
            transport: { server.receive($0) }))
        var configuration = OwnAnalytics.Configuration(app: "demo", endpoint: URL(string: "https://example.com")!)
        configuration.batchSize = batchSize
        engine.configure(configuration)
    }

    /// The app was deleted, then installed again.
    func reinstall() {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults().removePersistentDomain(forName: suite)
        launch()
    }

    func wait(_ seconds: TimeInterval) { now += seconds }

    func show(_ name: AnalyticsText, _ token: UUID = UUID()) -> UUID {
        engine.screenAppeared(token, name)
        engine.updateScreen()
        return token
    }

    func leave() async {
        engine.enterBackground()
        await engine.flush()
    }

    /// Lets tasks started by the engine finish.
    func settle() async { for _ in 0..<20 { await Task.yield() } }

    var sent: [Event] { server.batches.flatMap(\.events) }
    var waiting: [Event] { (engine.queue?.outbox.flatMap(\.events) ?? []) + (engine.queue?.entries.map(\.event) ?? []) }
}
