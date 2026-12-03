import XCTest
@testable import HomeLog

final class NearbySyncTests: XCTestCase {
    @MainActor
    func testPairedHomeExchangesEditsDeletionAndAttachmentsAcrossDevices() throws {
        let home = House(name: "Bungalow", address: "Private address")
        let secondHome = House(name: "Another home")
        let starter = House(name: L.t("my.home"))
        let file = Media(name: "Manual.pdf", bytes: Data([1, 2, 3]))
        let item = ArchiveItem(homeID: home.id, kind: .appliance, name: "Dryer", media: [file.id])
        let removed = ArchiveItem(homeID: home.id, kind: .paint, name: "Green")
        let privateItem = ArchiveItem(homeID: secondHome.id, kind: .bulb, name: "Never transferred")
        var task = CareTask(homeID: home.id, title: "Clean")
        task.leadDays = [5]
        let contractor = LocalContractor(homeID: home.id, name: "Electrician", service: .electrical)
        let hostArchive = Archive(houses: [home, secondHome], items: [item, removed, privateItem], tasks: [task],
                                  media: [file], contractors: [contractor])
        let host = HomeModel(initialState: AppData(archive: hostArchive, selectedHome: home.id, notifications: true))
        let guest = HomeModel(initialState: AppData(archive: Archive(houses: [starter]), selectedHome: starter.id))
        let id = try host.startNearbyPair()
        XCTAssertEqual(try guest.joinNearbyPair(id.uuidString), id)
        try exchange(id, host: host, guest: guest)
        XCTAssertEqual(guest.archive.houses, [home])
        XCTAssertEqual(guest.archive.media, [file])
        XCTAssertEqual(guest.archive.contractors, [contractor])
        XCTAssertTrue(guest.archive.tasks.first?.leadDays.isEmpty == true)
        XCTAssertFalse(guest.state.notifications)
        XCTAssertEqual(host.archive.tasks.first?.leadDays, [5])

        try guest.deleteItem(removed.id)
        try host.saveRoom(Room(homeID: home.id, name: "Laundry"))
        try exchange(id, host: host, guest: guest)
        XCTAssertFalse(host.archive.items.contains { $0.id == removed.id })
        XCTAssertEqual(guest.archive.rooms.map(\.name), ["Laundry"])
        XCTAssertTrue(host.archive.items.contains(privateItem))
        let replay = try XCTUnwrap(guest.nearbyRequest(pair: XCTUnwrap(guest.state.nearbyPairs?.first), preferGuest: nil))
        XCTAssertNil(try host.answerNearby(replay, pairID: id).snapshot)
        try guest.removeNearbyPair(id)
        XCTAssertEqual(guest.archive.houses, [home])
    }

    @MainActor
    func testConflictingEditsStayOnBothDevicesUntilUserChoosesVersion() throws {
        let home = House(name: "Home")
        let starter = House(name: L.t("my.home"))
        let item = ArchiveItem(homeID: home.id, kind: .appliance, name: "Fan")
        let host = HomeModel(initialState: AppData(archive: Archive(houses: [home], items: [item]), selectedHome: home.id))
        let guest = HomeModel(initialState: AppData(archive: Archive(houses: [starter]), selectedHome: starter.id))
        let id = try host.startNearbyPair()
        _ = try guest.joinNearbyPair(id.uuidString)
        try exchange(id, host: host, guest: guest)

        var left = item
        left.name = "Host fan"
        var right = item
        right.name = "Guest fan"
        try host.saveItem(left, newMedia: [])
        try guest.saveItem(right, newMedia: [])
        try guest.saveRoom(Room(homeID: home.id, name: "Guest room"))
        XCTAssertThrowsError(try exchange(id, host: host, guest: guest)) { XCTAssertEqual($0 as? NearbySyncError, .conflict) }
        XCTAssertEqual(host.items, [left])
        XCTAssertEqual(guest.items, [right])
        try exchange(id, host: host, guest: guest, preferGuest: false)
        XCTAssertEqual(host.items, [left])
        XCTAssertEqual(guest.items, [left])
        XCTAssertEqual(host.rooms.map(\.name), ["Guest room"])
    }

    @MainActor
    func testPairingDoesNotReplaceAnExistingFreeHome() throws {
        let home = House(name: "First device")
        let occupied = House(name: "Keep this home")
        let host = HomeModel(initialState: AppData(archive: Archive(houses: [home]), selectedHome: home.id))
        let guest = HomeModel(initialState: AppData(archive: Archive(houses: [occupied]), selectedHome: occupied.id),
                             purchases: Purchases(entitlement: Entitlement()))
        let id = try host.startNearbyPair()
        _ = try guest.joinNearbyPair(id.uuidString)
        XCTAssertThrowsError(try exchange(id, host: host, guest: guest)) { XCTAssertEqual($0 as? HomeError, .premium) }
        XCTAssertEqual(guest.archive.houses, [occupied])
        XCTAssertNil(guest.state.nearbyPairs?.first?.homeID)
    }

    func testTransportRejectsWrongCodeRoleAndModifiedCiphertext() throws {
        let secret = UUID()
        let request = NearbyRequest(nonce: UUID(), device: UUID(), version: nil, changes: nil, preferGuest: nil)
        let encrypted = try NearbyWire.seal(request, secret: secret, role: "request")
        XCTAssertEqual(try NearbyWire.open(NearbyRequest.self, encrypted, secret: secret, role: "request").nonce, request.nonce)
        XCTAssertThrowsError(try NearbyWire.open(NearbyRequest.self, encrypted, secret: UUID(), role: "request"))
        XCTAssertThrowsError(try NearbyWire.open(NearbyRequest.self, encrypted, secret: secret, role: "response"))
        var damaged = encrypted
        damaged[damaged.index(before: damaged.endIndex)] ^= 1
        XCTAssertThrowsError(try NearbyWire.open(NearbyRequest.self, damaged, secret: secret, role: "request"))
    }

    @MainActor
    private func exchange(_ id: UUID, host: HomeModel, guest: HomeModel, preferGuest: Bool? = nil) throws {
        let pair = try XCTUnwrap(guest.state.nearbyPairs?.first { $0.id == id })
        let request = try XCTUnwrap(guest.nearbyRequest(pair: pair, preferGuest: preferGuest))
        let response = try host.answerNearby(request, pairID: id)
        XCTAssertEqual(response.status, .synced)
        try guest.acceptNearby(response, request: request, pairID: id)
    }
}
