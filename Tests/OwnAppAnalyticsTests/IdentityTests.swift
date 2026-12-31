import Foundation
import Testing
@testable import OwnAppAnalytics

@MainActor
struct IdentityTests {
    let cloud = FakeCloud()

    func visit(_ device: Device) async {
        device.engine.enterForeground()
        device.wait(5)
        await device.leave()
    }

    @Test func sameUserAfterANewInstallation() async {
        let device = Device(cloud: cloud)
        device.engine.setEnabled(true)
        await visit(device)
        let before = device.server.batches[0]
        device.reinstall()
        #expect(device.engine.choice == nil)
        device.engine.setEnabled(true)
        await visit(device)
        let after = device.server.batches.last!
        #expect(after.user == before.user)
        #expect(after.install != before.install)
        #expect(after.previousUser == nil)
    }

    @Test func twoDevicesOfOneAccount() async {
        let phone = Device(cloud: cloud), tablet = Device(cloud: cloud)
        phone.engine.setEnabled(true)
        await visit(phone)
        tablet.engine.setEnabled(true)
        await visit(tablet)
        #expect(phone.server.batches[0].user == tablet.server.batches[0].user)
        #expect(phone.server.batches[0].install != tablet.server.batches[0].install)
    }

    @Test func withoutICloudEachInstallationIsAUser() async {
        let device = Device(cloud: cloud)
        cloud.isAvailable = false
        device.reinstall()
        device.engine.setEnabled(true)
        await visit(device)
        let before = device.server.batches[0].user
        device.reinstall()
        device.engine.setEnabled(true)
        await visit(device)
        #expect(device.server.batches.last?.user != before)
        #expect(cloud.value == nil)
    }

    @Test func waitsForICloudBeforeTheFirstBatch() async {
        let device = Device(cloud: cloud)
        device.engine.setEnabled(true)
        device.engine.enterForeground()
        await device.engine.flush()
        #expect(device.server.paths.isEmpty)
        let old = SharedIdentity.User(id: UUID.text(), created: 1_000)
        cloud.arrive(.init(user: old))
        await device.settle()
        #expect(device.server.batches.map(\.user) == [old.id])
        #expect(device.server.batches[0].previousUser == nil)
    }

    @Test func oldIdentifierArrivesTooLate() async {
        let device = Device(cloud: cloud)
        device.engine.setEnabled(true)
        await visit(device)
        let temporary = device.server.batches[0].user
        let old = SharedIdentity.User(id: UUID.text(), created: 1_000)
        cloud.arrive(.init(user: old))
        device.server.answer = 503
        await visit(device)
        device.server.answer = 200
        device.wait(60)
        await device.engine.flush()
        #expect(device.server.batches.suffix(2).allSatisfy { $0.user == old.id && $0.previousUser == temporary })
        await visit(device)
        #expect(device.server.batches.last?.user == old.id)
        #expect(device.server.batches.last?.previousUser == nil)
    }

    @Test func oldestIdentifierWinsOnBothDevices() async {
        let phone = Device(cloud: cloud)
        phone.engine.setEnabled(true)
        await visit(phone)
        let ours = cloud.value?.user
        cloud.arrive(.init(user: .init(id: UUID.text(), created: ours!.created + 10)))
        #expect(phone.engine.identity.user == ours?.id)
        #expect(cloud.value?.user == ours)
    }

    @Test func erasureStopsEveryDevice() async {
        let phone = Device(cloud: cloud), tablet = Device(cloud: cloud)
        phone.engine.setEnabled(true)
        await visit(phone)
        tablet.engine.setEnabled(true)
        await visit(tablet)
        let old = phone.engine.identity.user

        phone.wait(1)
        phone.engine.deleteData()
        await phone.settle()
        #expect(phone.server.paths.last == "/v1/erase")
        #expect(phone.engine.choice == false)
        #expect(phone.engine.identity.user == nil)

        cloud.arrive(cloud.value)
        #expect(tablet.engine.choice == false)
        #expect(tablet.engine.identity.user == nil)

        // They agree again later: a new user.
        phone.wait(10)
        phone.engine.setEnabled(true)
        await visit(phone)
        #expect(phone.server.batches.last?.user != old)
        tablet.engine.setEnabled(true)
        #expect(tablet.engine.identity.user == phone.engine.identity.user)
    }

    @Test func serverSaysTheUserWasErased() async {
        let device = Device(cloud: cloud)
        device.engine.setEnabled(true)
        device.server.answer = 410
        await visit(device)
        #expect(device.engine.choice == false)
        let old = device.server.batches[0].user
        device.server.answer = 200
        device.wait(10)
        device.engine.setEnabled(true)
        await visit(device)
        #expect(device.server.batches.last?.user != old)
    }

    @Test func erasureAfterTurningOff() async {
        let device = Device(cloud: cloud)
        device.engine.setEnabled(true)
        await visit(device)
        device.engine.setEnabled(false)
        device.engine.deleteData()
        await device.settle()
        #expect(device.server.paths.last == "/v1/erase")
    }

    /// Too many requests, or no network: the user sees nothing, and the server is told later, even after a new launch.
    @Test(arguments: [429, 503, 0]) func erasureWaitsForTheServer(answer: Int) async throws {
        let device = Device(cloud: cloud)
        device.engine.setEnabled(true)
        await visit(device)
        let user = try #require(device.engine.identity.user)
        device.server.answer = answer
        device.engine.deleteData()
        await device.settle()
        #expect(device.engine.choice == false)
        #expect(device.engine.identity.user == nil)
        #expect(device.engine.identity.erasures == [user])

        // Not before the delay, then at the next launch.
        let count = device.server.paths.count
        await device.engine.sendErasures()
        #expect(device.server.paths.count == count)
        device.server.answer = 200
        device.launch()
        await device.settle()
        #expect(try JSONDecoder().decode(Erasure.self, from: device.server.lastBody).user == user)
        #expect(device.engine.identity.erasures.isEmpty)
        #expect(device.engine.choice == false)
    }
}
