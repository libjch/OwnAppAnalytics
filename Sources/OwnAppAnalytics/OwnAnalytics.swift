import Foundation

/// Analytics sent to your own server, with the vocabulary of Google Analytics.
///
///     OwnAnalytics.configure(app: "my-app", endpoint: URL(string: "https://…")!)
///     OwnAnalytics.setAnalyticsCollectionEnabled(true)   // once the user agreed
///     OwnAnalytics.logEvent("share", parameters: ["format": "gpx"])
///
/// Nothing is recorded, stored or sent until the user agrees. Can be called from any thread.
///
/// Network and server errors never reach the app: nothing to catch, nothing to show. What could not be sent waits on the
/// device and leaves later.
public enum OwnAnalytics {
    public struct Configuration: Sendable {
        /// Name of the app, declared on the server. Not a secret.
        public var app: String
        /// Address of the server, without a path.
        public var endpoint: URL
        /// A batch is sent as soon as this many events wait.
        public var batchSize = 20
        /// A batch is sent at least this often while the app runs.
        public var interval: Duration = .seconds(3_600)
        /// Counts the devices of one iCloud account as one user, and recognises them after a new installation.
        /// Needs the iCloud capability with "Key-value storage"; without it, each installation is a user.
        public var sharesUserWithICloud = true
        /// Last change to each request, for example a header when the server is behind your own gateway.
        public var prepare: @Sendable (URLRequest) async throws -> URLRequest = { $0 }

        public init(app: String, endpoint: URL) {
            self.app = app
            self.endpoint = endpoint
        }
    }

    /// Call once at launch.
    public static func configure(app: String, endpoint: URL) { configure(Configuration(app: app, endpoint: endpoint)) }

    public static func configure(_ configuration: Configuration) {
        onMain { Engine.shared.configure(configuration) }
    }

    /// The answer of the user, kept between launches. `false` removes what was waiting on the device.
    public static func setAnalyticsCollectionEnabled(_ enabled: Bool) {
        onMain { Engine.shared.setEnabled(enabled) }
    }

    /// The answer of the user, nil when they were never asked.
    @MainActor public static var isAnalyticsCollectionEnabled: Bool? { Engine.shared.choice }

    /// At most 5 parameters. Names use lowercase letters, digits and `_`, and have at most 40 characters.
    public static func logEvent(_ name: AnalyticsText, parameters: [AnalyticsText: AnalyticsText]? = nil) {
        let time = Date()
        onMain { Engine.shared.logEvent(name, parameters ?? [:], at: time) }
    }

    /// Describes the user in all next events, for example their subscription. At most 3 properties, kept between launches. Nil removes one.
    public static func setUserProperty(_ value: AnalyticsText?, forName name: AnalyticsText) {
        onMain { Engine.shared.setUserProperty(value, forName: name) }
    }

    /// Turns collection off and forgets the user at once, here and on the other devices of their iCloud account. Their data
    /// is erased from the server as soon as it can be reached, at the next launch if needed.
    public static func deleteData() {
        onMain { Engine.shared.deleteData() }
    }

    /// Random identifier of the user, nil before they agree.
    @MainActor public static var userID: String? { Engine.shared.identity.user }

    /// Random identifier of this installation, nil when collection is off.
    @MainActor public static var installID: String? { Engine.shared.queue?.install }

    private static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(work) }
        }
    }
}
