import Foundation

/// The value shared by the devices of one iCloud account.
struct SharedIdentity: Codable, Equatable, Sendable {
    var user: User?
    /// The user asked to be erased: identifiers created until then must no longer be used, on any device.
    var erasedBefore: Int?

    struct User: Codable, Equatable, Sendable {
        var id: String
        /// Seconds since 1970. Between two identifiers of the same person, the oldest wins.
        var created: Int

        func isOlder(than other: User) -> Bool { (created, id) < (other.created, other.id) }
    }
}

@MainActor
protocol CloudStore: AnyObject {
    /// False when the app cannot use iCloud.
    func start(onChange: @escaping @MainActor () -> Void) -> Bool
    var value: SharedIdentity? { get set }
}

/// Chooses the identifier of the user. iCloud gives no delay: an app installed again may create an identifier before it
/// receives the old one, which then replaces it.
@MainActor
final class Identity {
    enum Outcome { case unchanged, erased }

    private struct Local: Codable, Equatable {
        var user: SharedIdentity.User?
        /// A batch was sent, or may have been, with this identifier.
        var isUsed = false
        /// Identifiers this device used before, not yet reported to the server.
        var previous: [String] = []
        /// Identifiers the server must still erase. Kept until it answers.
        var erasures: [String]?
    }

    static let key = "ownappanalytics.user"

    private let defaults: UserDefaults
    private let cloud: CloudStore?
    private let now: () -> Date
    private var isCloudAvailable = false
    private var local: Local { didSet { if local != oldValue { save() } } }

    /// False while an older identifier may still come from iCloud.
    private(set) var isSettled = false

    init(defaults: UserDefaults, cloud: CloudStore?, now: @escaping () -> Date) {
        self.defaults = defaults
        self.cloud = cloud
        self.now = now
        local = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Local.self, from: $0) } ?? Local()
    }

    /// Kept when collection is turned off, so that the user can still ask to be erased.
    var user: String? { local.user?.id }
    var previousUser: String? { local.previous.first }
    var erasures: [String] { local.erasures ?? [] }

    /// Listens to iCloud. `onChange` is called when it answers, even with nothing.
    func start(onChange: @escaping @MainActor () -> Void) {
        isCloudAvailable = cloud?.start { [weak self] in
            self?.isSettled = true
            onChange()
        } ?? false
    }

    /// Finds or creates the identifier. Called only when the user agreed.
    @discardableResult
    func resolve() -> Outcome {
        let shared = isCloudAvailable ? cloud?.value : nil
        let erased = shared?.erasedBefore ?? Int.min
        if let user = local.user, user.created <= erased { return .erased }
        if let theirs = shared?.user, theirs.created > erased {
            isSettled = true
            if let ours = local.user, ours.id != theirs.id {
                if theirs.isOlder(than: ours) {
                    if local.isUsed { local.previous.append(ours.id) }
                    local.user = theirs
                    local.isUsed = false
                } else {
                    share()
                }
            } else {
                local.user = theirs
            }
            return .unchanged
        }
        if local.user == nil {
            local.user = .init(id: UUID.text(), created: max(Int(now().timeIntervalSince1970), erased == .min ? 0 : erased + 1))
        }
        if local.isUsed || !isCloudAvailable { isSettled = true }
        if isSettled { share() }
        return .unchanged
    }

    /// Stops waiting for iCloud.
    func settle() {
        isSettled = true
        if local.user != nil { share() }
    }

    func willSend() { local.isUsed = true }
    func didReport(previousUser: String) { local.previous.removeAll { $0 == previousUser } }

    /// After an erasure. `everywhere`: the other devices of the account must stop too.
    func forget(everywhere: Bool) {
        // Another device may already have started again with a new identifier, which stays.
        if everywhere, isCloudAvailable, cloud?.value?.user == nil || cloud?.value?.user == local.user {
            cloud?.value = SharedIdentity(user: nil, erasedBefore: Int(now().timeIntervalSince1970))
        }
        local = Local(erasures: local.erasures)
        isSettled = false
    }

    /// Everything this device was known by must be erased from the server.
    func requestErasure() {
        let users = [local.user?.id].compactMap { $0 } + local.previous
        if !users.isEmpty { local.erasures = erasures + users }
        forget(everywhere: true)
    }

    func didErase(_ user: String) {
        let left = erasures.filter { $0 != user }
        local.erasures = left.isEmpty ? nil : left
    }

    private func share() {
        guard isCloudAvailable, let user = local.user, cloud?.value?.user != user else { return }
        cloud?.value = SharedIdentity(user: user, erasedBefore: cloud?.value?.erasedBefore)
    }

    private func save() {
        if local == Local() { defaults.removeObject(forKey: Self.key) } else { defaults.set(try? JSONEncoder().encode(local), forKey: Self.key) }
    }
}

/// iCloud key-value storage. Needs the iCloud capability with "Key-value storage" in the app.
@MainActor
final class UbiquitousStore: CloudStore {
    private let store = NSUbiquitousKeyValueStore.default
    private var observer: NSObjectProtocol?

    func start(onChange: @escaping @MainActor () -> Void) -> Bool {
        guard observer == nil else { return true }
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: .main
        ) { _ in MainActor.assumeIsolated { onChange() } }
        // False without the capability.
        return store.synchronize()
    }

    var value: SharedIdentity? {
        get { store.data(forKey: Identity.key).flatMap { try? JSONDecoder().decode(SharedIdentity.self, from: $0) } }
        set {
            store.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Identity.key)
            store.synchronize()
        }
    }
}
