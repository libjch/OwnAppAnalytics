import Foundation

/// What waits on the device, kept in one file that is not part of backups: a restored device is a new installation.
struct Queue: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var day: String
        var utcOffset: Int
        var event: Event
    }

    /// Events with a chosen batch identifier. Sent as they are until the server answers, so nothing is counted twice.
    struct Sealed: Codable, Equatable, Sendable {
        var batch = UUID.text()
        var day: String
        var utcOffset: Int
        var firstOfDay: Bool
        var context: Context
        var userProperties: [String: String]
        var events: [Event]
    }

    struct Session: Codable, Equatable, Sendable {
        var id: String
        var lastActive: Date
    }

    /// The current uninterrupted time on one screen, not yet turned into an event.
    struct Stretch: Codable, Equatable, Sendable {
        var screen: String?
        var since: Date
        /// False when this screen was already counted: more time on it is not a new view.
        var isNewView: Bool
    }

    static let maxEvents = 1_000
    static let maxEventsPerBatch = 100
    static let keepDays = 30

    var install = UUID.text()
    /// Context of `entries`. Events of a previous version of the app keep that version.
    var context: Context
    var userProperties: [String: String] = [:]
    var entries: [Entry] = []
    var outbox: [Sealed] = []
    /// Days already announced to the server by a `firstOfDay` batch.
    var announcedDays: [String] = []
    var session: Session?
    var stretch: Stretch?

    var isEmpty: Bool { entries.isEmpty && outbox.isEmpty }

    /// Turns the waiting events into batches: one day and one time zone each.
    mutating func seal() {
        var groups: [(first: Entry, events: [Event])] = []
        for entry in entries {
            if let index = groups.lastIndex(where: { $0.first.day == entry.day && $0.first.utcOffset == entry.utcOffset }),
               groups[index].events.count < Self.maxEventsPerBatch {
                groups[index].events.append(entry.event)
            } else {
                groups.append((entry, [entry.event]))
            }
        }
        for group in groups {
            let isFirst = !announcedDays.contains(group.first.day)
            if isFirst { announcedDays = announcedDays.suffix(Self.keepDays + 5) + [group.first.day] }
            outbox.append(Sealed(day: group.first.day, utcOffset: group.first.utcOffset, firstOfDay: isFirst,
                                 context: context, userProperties: userProperties, events: group.events))
        }
        entries = []
    }

    /// Bounds what is kept when the server cannot be reached for long. The oldest events go first.
    mutating func prune(notBefore oldest: String) {
        outbox.removeAll { $0.day < oldest }
        entries.removeAll { $0.day < oldest }
        var excess = outbox.reduce(entries.count) { $0 + $1.events.count } - Self.maxEvents
        while excess > 0, let first = outbox.first {
            excess -= first.events.count
            outbox.removeFirst()
        }
        if excess > 0 { entries.removeFirst(excess) }
    }
}

/// Reads and writes the queue.
struct QueueFile {
    var directory: URL
    private var file: URL { directory.appendingPathComponent("queue.json") }

    static var standard: QueueFile {
        QueueFile(directory: URL.applicationSupportDirectory.appending(path: "OwnAppAnalytics", directoryHint: .isDirectory))
    }

    func read() -> Queue? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Queue.self, from: $0) }
    }

    func write(_ queue: Queue) throws {
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // On the directory: an atomic write replaces the file, and its attributes with it.
            var directory = directory, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        }
        // Readable when the app runs in the background with the device locked.
        try JSONEncoder().encode(queue).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}
