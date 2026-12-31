import Foundation

/// The exchange format, described in spec/README.md. Nothing else ever leaves the device.
struct Batch: Codable, Equatable, Sendable {
    var v = 1
    var app: String
    var batch: String
    var user: String
    var install: String
    var day: String
    var utcOffset: Int
    var firstOfDay: Bool?
    var previousUser: String?
    var context: Context
    var userProperties: [String: String]?
    var events: [Event]
}

struct Event: Codable, Equatable, Sendable {
    var name: String
    var time: Int
    var session: String
    var seconds: Int?
    var params: [String: String]?
}

struct Context: Codable, Equatable, Sendable {
    var platform = "ios"
    var device: String
    var model: String
    var os: String
    var version: String
    var channel: String
    var language: String
    var country: String?
    var sdk = "0.1.0"
}

struct Erasure: Codable, Equatable, Sendable {
    var v = 1
    var app: String
    var user: String
}

extension UUID {
    /// The format uses lowercase identifiers.
    static func text() -> String { UUID().uuidString.lowercased() }
}
