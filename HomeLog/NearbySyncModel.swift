import Foundation

enum NearbySyncError: Error, Equatable { case conflict, unavailable, invalid }

struct NearbyPair: Codable, Equatable, Identifiable {
    var id: UUID { secret }
    let secret: UUID
    let device: UUID
    let isHost: Bool
    var homeID: UUID?
    var partner: UUID?
    var checkpoint: NearbySnapshot?
    var version: UUID?
}

struct NearbySnapshot: Codable, Equatable {
    let house: House
    let records: [String: ShareValue]
    let contractors: [UUID: LocalContractor]
    let quotes: [UUID: ServiceQuote]

    init?(home: UUID, archive: Archive) {
        guard let house = archive.houses.first(where: { $0.id == home }) else { return nil }
        self.house = house
        records = archive.shareSnapshot(home)
        contractors = Dictionary(uniqueKeysWithValues: (archive.contractors ?? []).filter { $0.homeID == home }.map { ($0.id, $0) })
        quotes = Dictionary(uniqueKeysWithValues: (archive.quotes ?? []).filter { $0.homeID == home }.map { ($0.id, $0) })
    }

    init(house: House, records: [String: ShareValue], contractors: [UUID: LocalContractor], quotes: [UUID: ServiceQuote]) {
        self.house = house
        self.records = records
        self.contractors = contractors
        self.quotes = quotes
    }

    func install(in archive: inout Archive) throws {
        let id = house.id
        guard records["Home-" + id.uuidString] == .home(ShareHouse(id: id, name: house.name, building: house.building)),
              contractors.allSatisfy({ $0.key == $0.value.id && $0.value.homeID == id && $0.value.valid }),
              quotes.allSatisfy({ $0.key == $0.value.id && $0.value.homeID == id && $0.value.valid })
        else { throw NearbySyncError.invalid }
        var draft = archive
        try draft.replaceSharedHome(id, with: records)
        guard let index = draft.houses.firstIndex(where: { $0.id == id }) else { throw NearbySyncError.invalid }
        draft.houses[index] = house
        draft.contractors = (draft.contractors ?? []).filter { $0.homeID != id } + contractors.values.sorted { $0.id.uuidString < $1.id.uuidString }
        draft.quotes = (draft.quotes ?? []).filter { $0.homeID != id } + quotes.values.sorted { $0.id.uuidString < $1.id.uuidString }
        try draft.validateLocalStorage()
        archive = draft
    }
}

struct NearbyEdit<Value: Codable & Equatable>: Codable {
    let prior: Value?
    let next: Value?

    func applying(to current: Value?, preferIncoming: Bool?) throws -> Value? {
        if current == prior || current == next { return next }
        if let preferIncoming { return preferIncoming ? next : current }
        throw NearbySyncError.conflict
    }
}

struct NearbyDelta: Codable {
    let home: UUID
    let house: NearbyEdit<House>?
    let records: [String: NearbyEdit<ShareValue>]
    let contractors: [UUID: NearbyEdit<LocalContractor>]
    let quotes: [UUID: NearbyEdit<ServiceQuote>]

    init(from base: NearbySnapshot?, to snapshot: NearbySnapshot) {
        home = snapshot.house.id
        house = base?.house == snapshot.house ? nil : NearbyEdit(prior: base?.house, next: snapshot.house)
        records = Self.difference(base?.records ?? [:], snapshot.records)
        contractors = Self.difference(base?.contractors ?? [:], snapshot.contractors)
        quotes = Self.difference(base?.quotes ?? [:], snapshot.quotes)
    }

    func applying(to original: NearbySnapshot, preferIncoming: Bool? = nil) throws -> NearbySnapshot {
        guard original.house.id == home else { throw NearbySyncError.invalid }
        var house = original.house
        if let edit = self.house {
            guard let updated = try edit.applying(to: house, preferIncoming: preferIncoming), updated.id == home else { throw NearbySyncError.invalid }
            house = updated
        }
        var values = try Self.apply(records, to: original.records, preferIncoming: preferIncoming)
        let metadata = ShareValue.home(ShareHouse(id: home, name: house.name, building: house.building))
        guard values[metadata.key] != nil else { throw NearbySyncError.invalid }
        values[metadata.key] = metadata
        return NearbySnapshot(house: house, records: values,
                              contractors: try Self.apply(contractors, to: original.contractors, preferIncoming: preferIncoming),
                              quotes: try Self.apply(quotes, to: original.quotes, preferIncoming: preferIncoming))
    }

    private static func difference<Key: Hashable, Value: Codable & Equatable>(_ base: [Key: Value], _ snapshot: [Key: Value]) -> [Key: NearbyEdit<Value>] {
        var edits: [Key: NearbyEdit<Value>] = [:]
        for key in Set(base.keys).union(snapshot.keys) where base[key] != snapshot[key] {
            edits[key] = NearbyEdit(prior: base[key], next: snapshot[key])
        }
        return edits
    }

    private static func apply<Key: Hashable, Value: Codable & Equatable>(_ edits: [Key: NearbyEdit<Value>], to original: [Key: Value],
                                                   preferIncoming: Bool?) throws -> [Key: Value] {
        var result = original
        for (key, value) in edits { result[key] = try value.applying(to: result[key], preferIncoming: preferIncoming) }
        return result
    }
}

struct NearbyRequest: Codable {
    let nonce: UUID
    let device: UUID
    let version: UUID?
    let changes: NearbyDelta?
    var preferGuest: Bool?
}

struct NearbyResponse: Codable {
    enum Status: String, Codable { case synced, conflict, unavailable, busy }
    let nonce: UUID
    let device: UUID
    let status: Status
    var snapshot: NearbySnapshot?
    var version: UUID?
}

extension HomeModel {
    func canSyncNearby(_ id: UUID) -> Bool {
        isOwnedHome(id) && canEditHome(id) && state.shares?[id]?.deleteRequested != true
    }

    func startNearbyPair() throws -> UUID {
        guard canSyncNearby(house.id) else { throw NearbySyncError.unavailable }
        if let pair = state.nearbyPairs?.first(where: { $0.homeID == house.id }) { return pair.id }
        let pair = NearbyPair(secret: UUID(), device: UUID(), isHost: true, homeID: house.id)
        try update { $0.nearbyPairs = ($0.nearbyPairs ?? []) + [pair] }
        return pair.id
    }

    func joinNearbyPair(_ code: String) throws -> UUID {
        guard let secret = UUID(uuidString: code.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw NearbySyncError.invalid }
        if state.nearbyPairs?.contains(where: { $0.id == secret }) == true { return secret }
        let pair = NearbyPair(secret: secret, device: UUID(), isHost: false)
        try update { $0.nearbyPairs = ($0.nearbyPairs ?? []) + [pair] }
        return secret
    }

    func removeNearbyPair(_ id: UUID) throws {
        try update { $0.nearbyPairs?.removeAll { $0.id == id } }
    }

    func nearbyRequest(pair: NearbyPair, preferGuest: Bool?) -> NearbyRequest? {
        guard nearbyMayApply, pair.homeID.map(canSyncNearby) ?? true else { return nil }
        let snapshot = pair.homeID.flatMap { NearbySnapshot(home: $0, archive: archive) }
        return NearbyRequest(nonce: UUID(), device: pair.device, version: pair.version,
                             changes: snapshot.map { NearbyDelta(from: pair.checkpoint, to: $0) }, preferGuest: preferGuest)
    }

    func answerNearby(_ request: NearbyRequest, pairID: UUID) throws -> NearbyResponse {
        guard var pair = state.nearbyPairs?.first(where: { $0.id == pairID && $0.isHost }),
              let home = pair.homeID, canSyncNearby(home),
              pair.partner == nil || pair.partner == request.device,
              let current = NearbySnapshot(home: home, archive: archive) else { throw NearbySyncError.unavailable }
        guard nearbyMayApply else { return NearbyResponse(nonce: request.nonce, device: pair.device, status: .busy) }
        let merged = try request.changes?.applying(to: current, preferIncoming: request.preferGuest) ?? current
        let needsCheckpoint = pair.checkpoint != merged || pair.version == nil || pair.partner == nil
        if needsCheckpoint {
            pair.partner = request.device
            pair.checkpoint = merged
            pair.version = UUID()
            try replaceNearby(merged == current ? nil : merged, pair: pair)
        }
        return NearbyResponse(nonce: request.nonce, device: pair.device, status: .synced,
                              snapshot: request.version == pair.version ? nil : merged, version: pair.version)
    }

    func acceptNearby(_ response: NearbyResponse, request: NearbyRequest, pairID: UUID) throws {
        guard var pair = state.nearbyPairs?.first(where: { $0.id == pairID && !$0.isHost }),
              response.nonce == request.nonce, let version = response.version,
              pair.partner == nil || pair.partner == response.device else { throw NearbySyncError.invalid }
        guard nearbyMayApply else { throw NearbySyncError.unavailable }
        guard let remote = response.snapshot else {
            guard version == pair.version else { throw NearbySyncError.invalid }
            return
        }
        let home = remote.house.id
        guard (pair.homeID == nil || pair.homeID == home), canSyncNearby(home),
              state.nearbyPairs?.contains(where: { $0.id != pairID && $0.homeID == home }) != true else { throw NearbySyncError.unavailable }
        let current = NearbySnapshot(home: home, archive: archive)
        let sent = try request.changes.flatMap { changes in try pair.checkpoint.map { try changes.applying(to: $0) } }
        let merged = try current.map {
            try NearbyDelta(from: sent, to: $0).applying(to: remote, preferIncoming: request.preferGuest)
        } ?? remote
        pair.homeID = home
        pair.partner = response.device
        pair.checkpoint = remote
        pair.version = version
        try replaceNearby(merged == current ? nil : merged, pair: pair)
    }

    private var nearbyMayApply: Bool {
        !loadingArchive && startupFailure == nil && (panel == nil || panel?.id == "nearby") && !serviceEditorOpen
    }

    private func replaceNearby(_ snapshot: NearbySnapshot?, pair: NearbyPair) throws {
        let firstLink = state.nearbyPairs?.first(where: { $0.id == pair.id })?.homeID == nil
        try update { draft in
            guard let index = draft.nearbyPairs?.firstIndex(where: { $0.id == pair.id }) else { throw NearbySyncError.unavailable }
            if let snapshot {
                let home = snapshot.house.id
                if !draft.archive.houses.contains(where: { $0.id == home }) {
                    if draft.archive.houses.count == 1, let empty = draft.archive.houses.first, empty == House(id: empty.id, name: L.t("my.home")),
                       draft.shares?[empty.id] == nil, let original = NearbySnapshot(home: empty.id, archive: draft.archive),
                       original.records.count == 1, original.contractors.isEmpty, original.quotes.isEmpty {
                        draft.archive.removeHome(empty.id)
                        draft.selectedHome = home
                    } else if !entitlement.allowsAdding(to: draft.ownHomeCount, limit: Entitlement.freeHomes) {
                        throw HomeError.premium
                    }
                }
                try snapshot.install(in: &draft.archive)
                if firstLink { draft.selectedHome = home }
            }
            draft.nearbyPairs?[index] = pair
        }
        if firstLink { todayPath = []; archivePath = [] }
        if snapshot != nil { clearCloudUndo(); syncReminders() }
    }
}
