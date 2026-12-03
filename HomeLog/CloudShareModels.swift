import Foundation

enum ShareRole: String, Codable, Hashable {
    case owner, editor, viewer

    var title: String {
        switch self {
        case .owner: L.t("share.owner")
        case .editor: L.t("share.edit")
        case .viewer: L.t("share.view")
        }
    }
}

enum ShareValue: Codable, Equatable {
    case home(ShareHouse), room(Room), item(ArchiveItem), care(CareTask), log(LogEntry), media(Media)
    case project(RenovationProject), task(RenovationTask), budget(RenovationBudgetItem), milestone(RenovationMilestone)

    var kind: String {
        switch self {
        case .home: "Home"
        case .room: "Room"
        case .item: "Item"
        case .care: "Care"
        case .log: "Log"
        case .media: "Media"
        case .project: "Project"
        case .task: "ProjectTask"
        case .budget: "ProjectBudget"
        case .milestone: "ProjectMilestone"
        }
    }

    var id: UUID {
        switch self {
        case .home(let value): value.id
        case .room(let value): value.id
        case .item(let value): value.id
        case .care(let value): value.id
        case .log(let value): value.id
        case .media(let value): value.id
        case .project(let value): value.id
        case .task(let value): value.id
        case .budget(let value): value.id
        case .milestone(let value): value.id
        }
    }

    var key: String { kind + "-" + id.uuidString }

    var parentProjectID: UUID? {
        switch self {
        case .task(let value): value.projectID
        case .budget(let value): value.projectID
        case .milestone(let value): value.projectID
        default: nil
        }
    }

    var dependencyKeys: [String] {
        func key(_ kind: String, _ id: UUID?) -> String? { id.map { kind + "-" + $0.uuidString } }
        switch self {
        case .item(let value):
            return [key("Room", value.roomID), key("Item", value.deviceID)].compactMap { $0 }
                + (value.extraRoomIDs ?? []).map { "Room-" + $0.uuidString }
                + value.media.map { "Media-" + $0.uuidString }
        case .care(let value):
            return [key("Room", value.roomID), key("Item", value.deviceID)].compactMap { $0 }
        case .log(let value):
            return [key("Room", value.roomID), key("Item", value.deviceID)].compactMap { $0 }
                + value.media.map { "Media-" + $0.uuidString }
        case .project(let value): return [key("Room", value.roomID)].compactMap { $0 }
        case .budget(let value): return [key("Project", value.projectID), key("Log", value.entryID)].compactMap { $0 }
        default: return [key("Project", parentProjectID)].compactMap { $0 }
        }
    }

    func cloudPayload() throws -> Data {
        var payload = self
        if case .media(var attachment) = self {
            attachment.bytes = Data()
            payload = .media(attachment)
        }
        return try JSONEncoder().encode(payload)
    }

    var draftDetail: String {
        let details: [String]
        switch self {
        case .home(let value):
            details = [value.name, value.building?.title ?? ""]
        case .room(let value):
            details = [value.name]
        case .item(let value):
            details = [value.name] + value.kind.fields.compactMap { field in
                let text = value[field]
                return text.isEmpty ? nil : field.title + " " + text
            }
        case .care(let value):
            details = [value.title, value.due.formatted, value.cycle.title,
                       L.t(value.enabled ? "enabled" : "paused")]
        case .log(let value):
            details = [value.title, value.day.formatted, value.vendor, value.notes,
                       value.amount.map { L.money($0, currency: value.currency) } ?? ""]
        case .media(let value):
            details = [value.name]
        case .project(let value):
            details = [value.name, value.status.title, value.start?.formatted ?? "", value.end?.formatted ?? "",
                       value.finished?.formatted ?? "", L.money(value.budget, currency: value.currency), value.notes]
        case .task(let value):
            details = [value.title, L.t(value.done == nil ? "project.openTask" : "completed"),
                       value.due?.formatted ?? "", value.done?.formatted ?? "", value.notes]
        case .budget(let value):
            details = [value.category, value.estimate.formatted(), value.notes]
        case .milestone(let value):
            details = [value.title, value.planned.formatted, value.actual?.formatted ?? "", value.notes]
        }
        return details.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func append(to archive: inout Archive) {
        switch self {
        case .home(let value): archive.houses.append(House(id: value.id, name: value.name, building: value.building))
        case .room(let value): archive.rooms.append(value)
        case .item(let value): archive.items.append(value)
        case .care(let value): archive.tasks.append(value)
        case .log(let value): archive.log.append(value)
        case .media(let value): archive.media.append(value)
        case .project(let value): archive.projects.append(value)
        case .task(let value): archive.projectTasks.append(value)
        case .budget(let value): archive.projectBudget.append(value)
        case .milestone(let value): archive.projectMilestones.append(value)
        }
    }
}

struct ShareHouse: Codable, Equatable {
    let id: UUID
    let name: String
    let building: BuildingType?
}

struct ShareServerRecord: Codable, Equatable {
    let value: ShareValue?
    let fields: Data
    let changeTag: String?
}

enum ShareZoneRead {
    struct ExpiredToken: Error {}

    struct Page<Token> {
        let records: [String: ShareServerRecord]
        let deletions: [String]
        let token: Token
        let more: Bool
    }

    @MainActor
    static func pull<Token>(from saved: [String: ShareServerRecord], token: Token?,
                            fetch: @MainActor (Token?) async throws -> Page<Token>) async throws
        -> (records: [String: ShareServerRecord], token: Token) {
        func read(start: Token?, baseline: [String: ShareServerRecord]) async throws
            -> (records: [String: ShareServerRecord], token: Token) {
            var current = baseline
            var cursor = start
            while true {
                let page = try await fetch(cursor)
                for key in page.deletions { current[key] = nil }
                current.merge(page.records) { _, latest in latest }
                if !page.more { return (current, page.token) }
                cursor = page.token
            }
        }
        do { return try await read(start: token, baseline: token == nil ? [:] : saved) }
        catch is ExpiredToken { return try await read(start: nil, baseline: [:]) }
    }
}

struct ShareEdit: Codable, Equatable {
    let key: String
    let before: ShareValue?
    let after: ShareValue?
}

struct ShareEditBaseline {
    let homeID: UUID
    let keys: Set<String>
    let values: [String: ShareValue]

    func conflictingDraft(_ batch: ShareBatch) -> ShareBatch? {
        guard batch.edits.contains(where: { keys.contains($0.key) && $0.before != values[$0.key] })
        else { return nil }
        let edits = batch.edits.map { edit in
            ShareEdit(key: edit.key, before: keys.contains(edit.key) ? values[edit.key] : edit.before, after: edit.after)
        }.filter { $0.before != $0.after }
        let snapshot = values.merging(batch.dependencies ?? [:]) { original, _ in original }
        return ShareBatch(edits: edits).retainingDependencies(from: snapshot)
    }
}

struct ShareBatch: Codable, Equatable, Identifiable {
    var id = UUID()
    let edits: [ShareEdit]
    var completionID: UUID? = nil
    var dependencies: [String: ShareValue]? = nil

    static func difference(_ previous: [String: ShareValue], _ updated: [String: ShareValue],
                           completionID: UUID? = nil) -> Self {
        let edits = Set(previous.keys).union(updated.keys).sorted().compactMap { key -> ShareEdit? in
            guard previous[key] != updated[key] else { return nil }
            return ShareEdit(key: key, before: previous[key], after: updated[key])
        }
        return Self(edits: edits, completionID: completionID).retainingDependencies(from: updated)
    }

    func retainingDependencies(from snapshot: [String: ShareValue]) -> Self {
        var result = self
        var retained = dependencies ?? [:]
        var visited = Set(edits.map(\.key))
        var keys = edits.compactMap(\.after).flatMap(\.dependencyKeys)
        while let key = keys.popLast() {
            guard visited.insert(key).inserted, let value = retained[key] ?? snapshot[key] else { continue }
            retained[key] = value
            keys += value.dependencyKeys
        }
        if !retained.isEmpty { result.dependencies = retained }
        return result
    }

    func missingDependencies(in snapshot: [String: ShareValue]) -> [String: ShareValue] {
        (dependencies ?? [:]).filter { snapshot[$0.key] == nil }
    }

    func restoresRecords(in snapshot: [String: ShareValue]) -> Bool {
        !missingDependencies(in: snapshot).isEmpty ||
            edits.contains { $0.before != nil && $0.after != nil && snapshot[$0.key] == nil }
    }

    private var removedProjects: Set<UUID> {
        Set(edits.compactMap { edit in
            guard edit.after == nil, case .project(let project) = edit.before else { return nil }
            return project.id
        })
    }

    var deletesProject: Bool { !removedProjects.isEmpty }

    func cloudEdits(_ remaining: [ShareEdit]) -> [ShareEdit] {
        let removed = removedProjects
        return remaining.filter {
            guard $0.after == nil, let parent = $0.before?.parentProjectID else { return true }
            return !removed.contains(parent)
        }
    }

    func unapplied(in snapshot: [String: ShareValue]) -> [ShareEdit]? {
        let removed = removedProjects
        if !removed.isEmpty {
            let originalChildren = Set(edits.compactMap { edit -> String? in
                guard let parent = edit.before?.parentProjectID, removed.contains(parent) else { return nil }
                return edit.key
            })
            guard !snapshot.values.contains(where: {
                $0.parentProjectID.map(removed.contains) == true && !originalChildren.contains($0.key)
            }) else { return nil }
        }
        if let completionID, let taskEdit = edits.first(where: { $0.key.hasPrefix("Care-") }),
           case .care(let former) = taskEdit.before,
           case .log(let entry) = snapshot["Log-" + completionID.uuidString],
           entry.kind == .maintenance, entry.taskID == former.id, entry.homeID == former.homeID,
           snapshot[taskEdit.key] != taskEdit.before {
            return []
        }
        var result: [ShareEdit] = []
        for edit in edits where snapshot[edit.key] != edit.after {
            guard snapshot[edit.key] == edit.before else { return nil }
            result.append(edit)
        }
        return result
    }

    func apply(to snapshot: inout [String: ShareValue], edits: [ShareEdit]? = nil) {
        for edit in edits ?? self.edits { snapshot[edit.key] = edit.after }
    }

}

enum ShareRequest {
    static let maxRecords = 100
    static let maxRecordBytes = 900_000
    static let maxRequestBytes = 1_800_000

    static func includingFence(_ edits: [ShareEdit], home: ShareValue?) throws -> [ShareEdit] {
        guard let home, home.kind == "Home" else { throw HomeError.invalid }
        if edits.contains(where: { $0.key == home.key }) { return edits }
        return edits + [ShareEdit(key: home.key, before: home, after: home)]
    }

    static func prefix(_ edits: [ShareEdit], reserveFence: Bool) throws -> [ShareEdit] {
        let maxCount = maxRecords - (reserveFence ? 1 : 0)
        var bytes = reserveFence ? 16_384 : 0
        var result: [ShareEdit] = []
        for edit in edits.prefix(maxCount) {
            let size = try (edit.after?.cloudPayload().count ?? 0) + 4_096
            guard size <= maxRecordBytes else { throw HomeError.shareTooLarge }
            if bytes + size > maxRequestBytes { break }
            bytes += size
            result.append(edit)
        }
        return result
    }

    static func validate(_ edits: [ShareEdit], reserveFence: Bool = true) throws {
        guard try prefix(edits, reserveFence: reserveFence).count == edits.count else {
            throw HomeError.shareTooLarge
        }
    }
}

struct ShareBinding: Codable, Equatable {
    let homeID: UUID
    let owner: String
    let account: String
    var role: ShareRole
    var published = false
    var token: Data?
    var server: [String: ShareServerRecord] = [:]
    var pending: [ShareBatch] = []
    var conflicts: [ShareBatch] = []
    var publicationBase: [String: ShareValue]? = nil
    var publicationStaged: Bool? = nil
    var deleteRequested: Bool? = nil
    var stopRequested: Bool? = nil

    func allowsEditing(verifiedAccount: String?, identityChanging: Bool, offlineFixture: Bool = false) -> Bool {
        guard deleteRequested != true else { return false }
        return role == .owner || (role == .editor && !identityChanging && (offlineFixture || account == verifiedAccount))
    }

    var zoneName: String { Self.zoneName(homeID) }
    static func zoneName(_ home: UUID) -> String { "HomeLog-" + home.uuidString }

    static func homeID(zoneName: String) -> UUID? {
        guard zoneName.hasPrefix("HomeLog-"), let id = UUID(uuidString: String(zoneName.dropFirst(8))),
              zoneName == Self.zoneName(id) else { return nil }
        return id
    }

    var retiredProjectChildren: [ShareEdit] {
        server.values.compactMap { record in
            guard let value = record.value, let parent = value.parentProjectID,
                  let project = server["Project-" + parent.uuidString], project.value == nil else { return nil }
            return ShareEdit(key: value.key, before: value, after: nil)
        }.sorted { $0.key < $1.key }
    }

    var serverValues: [String: ShareValue] {
        let retired = Set(retiredProjectChildren.map(\.key))
        return server.compactMapValues(\.value).filter { !retired.contains($0.key) }
    }

    mutating func quarantine(_ batch: ShareBatch) {
        pending.removeAll { $0.id == batch.id }
        if !conflicts.contains(where: { $0.id == batch.id }) { conflicts.append(batch) }
    }

    static func staleReminders(before: [String: ShareServerRecord], after: [String: ShareServerRecord]) -> Set<UUID> {
        Set(before.compactMap { key, record in
            guard case .care(let previous) = record.value else { return nil }
            guard case .care(let latest) = after[key]?.value else { return previous.id }
            return latest.due != previous.due || latest.enabled != previous.enabled ? previous.id : nil
        })
    }

    mutating func finishPublication(from latest: Self, local: [String: ShareValue]) throws -> [String: ShareValue] {
        guard let base = latest.publicationBase else { throw HomeError.invalid }
        published = true
        publicationBase = nil
        publicationStaged = nil
        pending = latest.pending
        conflicts = latest.conflicts
        if latest.publicationStaged != true {
            let remote = serverValues
            let unmatched = base.keys.sorted().compactMap { key -> ShareEdit? in
                guard let value = base[key], value == local[key], value != remote[key] else { return nil }
                return ShareEdit(key: key, before: remote[key], after: value)
            }
            if !unmatched.isEmpty { conflicts.append(ShareBatch(edits: unmatched).retainingDependencies(from: local)) }
        }
        var expected = base
        for batch in pending { batch.apply(to: &expected) }
        let unqueued = ShareBatch.difference(expected, local)
        if !unqueued.edits.isEmpty { pending.append(unqueued) }
        return try reconcile()
    }

    mutating func reconcile() throws -> [String: ShareValue] {
        var snapshot = serverValues
        _ = try Archive.sharedFragment(snapshot, homeID: homeID)
        var queue: [ShareBatch] = []
        for batch in pending {
            if let edits = batch.unapplied(in: snapshot) {
                guard !edits.isEmpty else { continue }
                var candidate = snapshot
                batch.apply(to: &candidate, edits: edits)
                if role != .viewer, (try? Archive.sharedFragment(candidate, homeID: homeID)) != nil {
                    snapshot = candidate
                    queue.append(batch)
                    continue
                }
            }
            conflicts.append(batch)
        }
        pending = queue
        return snapshot
    }
}

extension Archive {
    func shareSnapshot(_ homeID: UUID) -> [String: ShareValue] {
        guard let house = houses.first(where: { $0.id == homeID }) else { return [:] }
        var values: [ShareValue] = [.home(ShareHouse(id: homeID, name: house.name, building: house.building))]
        values += rooms.filter { $0.homeID == homeID }.map(ShareValue.room)
        let homeItems = items.filter { $0.homeID == homeID }
        let homeLog = log.filter { $0.homeID == homeID }
        values += homeItems.map(ShareValue.item)
        values += homeLog.map(ShareValue.log)
        values += tasks.filter { $0.homeID == homeID }.map { task in
            var shared = task
            shared.reminders = true
            shared.leadDays = []
            shared.snoozeUntil = nil
            return .care(shared)
        }
        let attachments = Set(homeItems.flatMap(\.media) + homeLog.flatMap(\.media))
        values += media.filter { attachments.contains($0.id) }.map(ShareValue.media)
        let homeProjects = projects.filter { $0.homeID == homeID }
        let ids = Set(homeProjects.map(\.id))
        values += homeProjects.map(ShareValue.project)
        values += projectTasks.filter { ids.contains($0.projectID) }.map(ShareValue.task)
        values += projectBudget.filter { ids.contains($0.projectID) }.map(ShareValue.budget)
        values += projectMilestones.filter { ids.contains($0.projectID) }.map(ShareValue.milestone)
        return Dictionary(uniqueKeysWithValues: values.map { ($0.key, $0) })
    }

    static func sharedFragment(_ values: [String: ShareValue], homeID: UUID) throws -> Archive {
        var fragment = Archive()
        for (key, value) in values.sorted(by: { $0.key < $1.key }) {
            guard key == value.key else { throw HomeError.invalid }
            value.append(to: &fragment)
        }
        let referenced = Set(fragment.items.flatMap(\.media) + fragment.log.flatMap(\.media))
        guard fragment.houses.map(\.id) == [homeID], referenced == Set(fragment.media.map(\.id)),
              fragment.tasks.allSatisfy({ $0.reminders && $0.leadDays.isEmpty && $0.snoozeUntil == nil })
        else { throw HomeError.invalid }
        try Backup.validate(fragment)
        return fragment
    }

    mutating func replaceSharedHome(_ id: UUID, with snapshot: [String: ShareValue]) throws {
        var fragment = try Self.sharedFragment(snapshot, homeID: id)
        let index = houses.firstIndex { $0.id == id } ?? houses.endIndex
        if let existing = houses.first(where: { $0.id == id }) {
            fragment.houses[0].address = existing.address
            fragment.houses[0].owner = existing.owner
            fragment.houses[0].contact = existing.contact
        }
        let currentTasks = Dictionary(uniqueKeysWithValues: tasks.filter { $0.homeID == id }.map { ($0.id, $0) })
        for index in fragment.tasks.indices {
            if let local = currentTasks[fragment.tasks[index].id] {
                fragment.tasks[index].reminders = local.reminders
                fragment.tasks[index].leadDays = local.leadDays
                if fragment.tasks[index].due == local.due { fragment.tasks[index].snoozeUntil = local.snoozeUntil }
            }
        }
        removeHome(id, keepLocalPlanning: true)
        let home = fragment.houses.removeFirst()
        try append(fragment)
        houses.insert(home, at: min(index, houses.endIndex))
        try Backup.validate(self, mediaQuota: nil)
    }

    func validateLocalStorage() throws {
        try Backup.validate(self, mediaQuota: nil)
        let sizes = Dictionary(uniqueKeysWithValues: media.map { ($0.id, $0.bytes.count) })
        var attached: [UUID: Set<UUID>] = [:]
        for item in items { attached[item.homeID, default: []].formUnion(item.media) }
        for entry in log { attached[entry.homeID, default: []].formUnion(entry.media) }
        for ids in attached.values where ids.reduce(0, { $0 + (sizes[$1] ?? 0) }) > Backup.totalMediaLimit {
            throw HomeError.tooLarge
        }
    }

    mutating func removeHome(_ id: UUID, keepLocalPlanning: Bool = false) {
        houses.removeAll { $0.id == id }
        rooms.removeAll { $0.homeID == id }
        items.removeAll { $0.homeID == id }
        tasks.removeAll { $0.homeID == id }
        log.removeAll { $0.homeID == id }
        if !keepLocalPlanning {
            contractors?.removeAll { $0.homeID == id }
            quotes?.removeAll { $0.homeID == id }
        }
        for project in projects.filter({ $0.homeID == id }) { removeProject(project.id) }
        let used = Set(items.flatMap(\.media) + log.flatMap(\.media))
        media.removeAll { !used.contains($0.id) }
    }

    mutating func append(_ fragment: Archive) throws {
        houses += fragment.houses
        rooms += fragment.rooms
        items += fragment.items
        tasks += fragment.tasks
        log += fragment.log
        projects += fragment.projects
        projectTasks += fragment.projectTasks
        projectBudget += fragment.projectBudget
        projectMilestones += fragment.projectMilestones
        if let incoming = fragment.contractors { contractors = (contractors ?? []) + incoming }
        if let incoming = fragment.quotes { quotes = (quotes ?? []) + incoming }
        let existing = Dictionary(uniqueKeysWithValues: media.map { ($0.id, $0) })
        for attachment in fragment.media {
            if let current = existing[attachment.id] {
                guard current == attachment else { throw HomeError.invalid }
            } else { media.append(attachment) }
        }
    }
}
