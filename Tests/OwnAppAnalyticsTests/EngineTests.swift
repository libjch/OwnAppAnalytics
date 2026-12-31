import Foundation
import Testing
@testable import OwnAppAnalytics

@MainActor
struct EngineTests {
    let device = Device()
    var engine: Engine { device.engine }

    // MARK: Agreement

    @Test func nothingIsKeptWithoutAgreement() async {
        engine.enterForeground()
        _ = device.show("map")
        engine.logEvent("share", [:], at: device.now)
        await device.leave()
        #expect(engine.choice == nil)
        #expect(engine.queue == nil)
        #expect(engine.identity.user == nil)
        #expect(device.cloud.value == nil)
        #expect(device.server.paths.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: device.directory.path))
    }

    @Test func agreementCountsTheScreenOnDisplay() async {
        engine.enterForeground()
        _ = device.show("map")
        device.wait(100)
        engine.setEnabled(true)
        device.wait(30)
        await device.leave()
        #expect(device.sent.map(\.name) == ["session_start", "screen_view"])
        #expect(device.sent.last?.seconds == 30)
    }

    @Test func turningOffRemovesWhatWaits() async {
        engine.setEnabled(true)
        engine.enterForeground()
        engine.logEvent("share", [:], at: device.now)
        let user = engine.identity.user
        engine.setEnabled(false)
        #expect(!FileManager.default.fileExists(atPath: device.directory.path))
        await device.leave()
        #expect(device.server.paths.isEmpty)
        // Still known, to be able to erase it.
        #expect(engine.identity.user == user)
        device.launch()
        #expect(engine.queue == nil)
    }

    // MARK: Format

    /// The first batch of spec/valid/ios-session.json, which the server accepts.
    @Test func batchMatchesTheSharedExample() async throws {
        engine.setUserProperty("trial", forName: "plan")
        engine.setEnabled(true)
        engine.enterForeground()
        _ = device.show("route_map")
        device.wait(40)
        engine.logEvent("share", ["format": "gpx"], at: device.now)
        device.wait(55)
        engine.enterBackground()
        device.wait(120)
        engine.enterForeground()
        device.wait(30)
        await device.leave()

        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../spec/valid/ios-session.json")
        var expected = try JSONDecoder().decode(Batch.self, from: Data(contentsOf: url))
        let batch = try #require(device.server.batches.first)
        #expect(device.server.batches.count == 1)
        expected.batch = batch.batch
        expected.user = batch.user
        expected.install = batch.install
        let session = try #require(batch.events.first?.session)
        for index in expected.events.indices { expected.events[index].session = session }
        #expect(batch == expected)
        // Same keys too: nothing more than the example is sent.
        let keys = { (data: Data) in Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys) }
        #expect(try keys(device.server.lastBody) == keys(Data(contentsOf: url)))
        #expect([batch.batch, batch.user, batch.install].allSatisfy { $0.wholeMatch(of: /[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/) != nil })
        #expect(session.wholeMatch(of: /[0-9a-f]{8}/) != nil)
    }

    @Test func refusedNamesAndParameters() {
        engine.setEnabled(true)
        engine.enterForeground()
        let before = device.waiting.count
        engine.logEvent("Share PDF", [:], at: device.now)
        engine.logEvent("session_start", [:], at: device.now)
        engine.logEvent("share", ["a": 1, "b": 2, "c": 3, "d": 4, "e": 5, "f": 6], at: device.now)
        engine.logEvent("share", ["note": ""], at: device.now)
        #expect(device.waiting.count == before)
        engine.logEvent("share", ["count": 3, "on": true, "off": AnalyticsText(false)], at: device.now)
        #expect(device.waiting.last?.params == ["count": "3", "on": "true", "off": "false"])
    }

    @Test func daysFollowLocalTime() {
        #expect(Engine.day(1_799_136_000, utcOffset: 60) == "2027-01-05")
        #expect(Engine.day(1_799_136_000 - 9 * 3_600 + 1, utcOffset: 60) == "2027-01-05")
        #expect(Engine.day(1_799_136_000 - 9 * 3_600 - 1, utcOffset: 60) == "2027-01-04")
    }

    // MARK: Screens and sessions

    @Test func screensAndTheirTime() async {
        engine.setEnabled(true)
        engine.enterForeground()
        let list = device.show("list")
        device.wait(10)
        let detail = device.show("detail")
        engine.screenDisappeared(list)
        engine.updateScreen()
        device.wait(20)
        // Back: the list appears before the detail disappears.
        engine.screenAppeared(list, "list")
        engine.screenDisappeared(detail)
        engine.updateScreen()
        device.wait(5)
        // A sheet covers the list, which does not disappear.
        let sheet = device.show("filters")
        device.wait(7)
        engine.screenDisappeared(sheet)
        engine.updateScreen()
        device.wait(3)
        await device.leave()
        let views = device.sent.filter { $0.name == "screen_view" }
        #expect(views.map { $0.params?["screen_name"] } == ["list", "detail", "list", "filters", "list"])
        #expect(views.map(\.seconds) == [10, 20, 5, 7, 3])
    }

    @Test func screenViewOfGoogleAnalytics() async {
        engine.setEnabled(true)
        engine.enterForeground()
        engine.logEvent("screen_view", ["screen_name": "home"], at: device.now)
        engine.updateScreen()
        device.wait(4)
        engine.logEvent("screen_view", ["screen_name": "home"], at: device.now)
        engine.updateScreen()
        await device.leave()
        #expect(device.sent.filter { $0.name == "screen_view" }.map(\.seconds) == [4, 0])
    }

    @Test func sessionEndsAfterThirtyMinutesAway() async {
        engine.setEnabled(true)
        engine.enterForeground()
        _ = device.show("map")
        for pause: TimeInterval in [29 * 60, 31 * 60] {
            device.wait(60)
            await device.leave()
            device.wait(pause)
            engine.enterForeground()
        }
        device.wait(60)
        await device.leave()
        #expect(device.sent.map(\.name) == ["session_start", "screen_view", "user_engagement", "session_start", "screen_view"])
        #expect(Set(device.sent.map(\.session)).count == 2)
        #expect(device.sent.compactMap(\.seconds).reduce(0, +) == 180)
    }

    @Test func longTimeOnOneScreenIsReportedInParts() async {
        engine.setEnabled(true)
        engine.enterForeground()
        _ = device.show("map")
        device.wait(3_600)
        engine.identity.settle()
        await engine.intervalPassed()
        #expect(device.sent.last?.seconds == 3_600)
        device.wait(600)
        await device.leave()
        #expect(device.sent.filter { $0.name == "screen_view" }.count == 1)
        #expect(device.sent.last?.name == "user_engagement")
        #expect(device.sent.last?.seconds == 600)
    }

    @Test func nothingIsRecordedInTheBackground() async {
        engine.setEnabled(true)
        engine.enterForeground()
        await device.leave()
        let count = device.server.paths.count
        device.wait(7_200)
        await engine.intervalPassed()
        #expect(device.server.paths.count == count)
    }

    @Test func appKilledInTheForeground() async {
        engine.setEnabled(true)
        engine.enterForeground()
        _ = device.show("map")
        device.wait(50)
        engine.logEvent("share", [:], at: device.now)
        device.wait(86_400)
        device.launch()
        let view = device.waiting.first { $0.name == "screen_view" }
        #expect(view?.seconds == 50)
        #expect(view?.params == ["screen_name": "map"])
    }

    // MARK: Sending

    @Test func twentyEventsAreSentAtOnce() async {
        engine.setEnabled(true)
        engine.enterForeground()
        engine.identity.settle()
        for _ in 0..<18 { engine.logEvent("tap", [:], at: device.now) }
        await device.settle()
        #expect(device.server.batches.isEmpty)
        engine.logEvent("tap", [:], at: device.now)
        await device.settle()
        #expect(device.server.batches.map(\.events.count) == [20])
    }

    @Test func failuresKeepTheSameBatchAndSpaceOutAttempts() async {
        engine.setEnabled(true)
        engine.enterForeground()
        device.server.answer = 503
        await device.leave()
        let first = device.server.batches[0].batch
        for delay in [60.0, 300, 900, 3_600, 3_600] {
            let count = device.server.paths.count
            device.wait(delay - 1)
            await engine.flush()
            #expect(device.server.paths.count == count)
            device.wait(1)
            await engine.flush()
            #expect(device.server.paths.count == count + 1)
        }
        device.server.answer = 200
        device.wait(3_600)
        await engine.flush()
        #expect(Set(device.server.batches.map(\.batch)) == [first])
        #expect(engine.queue?.isEmpty == true)
    }

    @Test func leftoversAreSentAtLaunchWithTheirVersion() async {
        engine.setEnabled(true)
        engine.enterForeground()
        engine.logEvent("share", [:], at: device.now)
        device.server.answer = 0
        await device.leave()
        device.server.answer = 200
        device.context.version = "1.6 (40)"
        device.launch()
        await engine.flush()
        engine.enterForeground()
        await device.leave()
        #expect(device.server.batches.dropFirst().map(\.context.version).first == "1.5 (39)")
        engine.logEvent("share", [:], at: device.now)
        await engine.flush()
        #expect(device.server.batches.last?.context.version == "1.6 (40)")
    }

    @Test func refusedBatchIsRemoved() async {
        engine.setEnabled(true)
        engine.enterForeground()
        device.server.answer = 400
        await device.leave()
        #expect(engine.queue?.isEmpty == true)
    }

    @Test func firstOfDayIsAnnouncedOnce() async {
        engine.setEnabled(true)
        engine.enterForeground()
        await device.leave()
        for wait in [60.0, 60, 86_400] {
            device.wait(wait)
            engine.logEvent("tap", [:], at: device.now)
            await engine.flush()
        }
        #expect(device.server.batches.map(\.firstOfDay) == [true, nil, nil, true])
        #expect(device.server.batches.last?.day == "2027-01-06")
    }

    @Test func midnightSplitsBatches() async {
        engine.setEnabled(true)
        engine.enterForeground()
        engine.logEvent("late", [:], at: device.now)
        device.wait(16 * 3_600)
        engine.logEvent("early", [:], at: device.now)
        await device.leave()
        #expect(device.server.batches.map(\.day) == ["2027-01-05", "2027-01-06"])
    }

    @Test func queueIsBounded() {
        engine.setEnabled(true)
        var queue = engine.queue!
        let event = Event(name: "tap", time: 0, session: "00000000")
        queue.entries = (0..<1_500).map { .init(day: "2027-01-05", utcOffset: $0 / 700, event: event) }
        queue.seal()
        queue.entries = [.init(day: "2027-01-05", utcOffset: 0, event: event), .init(day: "2026-11-01", utcOffset: 0, event: event)]
        queue.prune(notBefore: "2026-12-06")
        #expect(queue.entries.count == 1)
        #expect(queue.outbox.allSatisfy { $0.events.count <= 100 })
        #expect((900...1_000).contains(queue.outbox.reduce(1) { $0 + $1.events.count }))
    }

    @Test func userPropertiesChangeWithTheirEvents() async {
        engine.setEnabled(true)
        engine.enterForeground()
        engine.setUserProperty("trial", forName: "plan")
        engine.logEvent("before", [:], at: device.now)
        engine.setUserProperty("paid", forName: "plan")
        engine.logEvent("after", [:], at: device.now)
        await device.leave()
        let plan = { (name: String) in device.server.batches.first { $0.events.contains { $0.name == name } }?.userProperties }
        #expect(plan("before") == ["plan": "trial"])
        #expect(plan("after") == ["plan": "paid"])
        device.launch()
        #expect(engine.queue?.userProperties == ["plan": "paid"])
        engine.setUserProperty(nil, forName: "plan")
        #expect(engine.queue?.userProperties == [:])
    }
}
