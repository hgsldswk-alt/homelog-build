import CryptoKit
import Foundation

struct TaskTemplate: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    var cycle: Cycle
    var note: String = ""

    private enum CodingKeys: String, CodingKey { case title, cycle }

    init(title: String, cycle: Cycle, note: String = "") {
        self.title = title
        self.cycle = cycle
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        title = try values.decode(String.self, forKey: .title)
        cycle = try values.decode(Cycle.self, forKey: .cycle)
    }

    var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && title.count <= 100 && !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && cycle.valid
    }

    static func additions(_ templates: [Self], archive: Archive, homeID: UUID, start: CivilDay) throws -> [CareTask] {
        var known = Set(archive.tasks.filter { $0.homeID == homeID }.map { identity($0.title) })
        let existingTaskIDs = Set(archive.tasks.map(\.id))
        let previousTaskIDs = Set(archive.log.filter { $0.homeID == homeID }.compactMap(\.taskID))
        var result: [CareTask] = []
        for item in templates {
            guard item.valid else { throw HomeError.invalid }
            guard known.insert(identity(item.title)).inserted else { continue }
            let due = item.cycle.unit == .season ? item.cycle.next(after: start.adding(.day, -1)) : start
            var task = CareTask(homeID: homeID, title: item.title.trimmingCharacters(in: .whitespaces), cycle: item.cycle, due: due)
            task.id = StableID.make("checklist/\(homeID.uuidString)/\(identity(item.title))")
            while previousTaskIDs.contains(task.id) && !existingTaskIDs.contains(task.id) {
                task.id = StableID.make("checklist/reimport/\(task.id.uuidString)")
            }
            guard !existingTaskIDs.contains(task.id) else { continue }
            result.append(task)
        }
        return result
    }

    private static func identity(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

enum ChecklistCode {
    private static let prefix = "HL1:"
    static let maxLength = 24_000
    static let maxTasks = 40

    private struct Payload: Codable {
        let version: Int
        let tasks: [TaskTemplate]
    }

    static func encode(_ tasks: [TaskTemplate]) throws -> String {
        guard (1...maxTasks).contains(tasks.count), tasks.allSatisfy(\.valid) else { throw HomeError.invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let code = prefix + (try encoder.encode(Payload(version: 1, tasks: tasks))).base64EncodedString()
        guard code.utf8.count <= maxLength else { throw HomeError.tooLarge }
        return code
    }

    static func decode(_ input: String) throws -> [TaskTemplate] {
        guard input.utf8.count <= maxLength else { throw HomeError.tooLarge }
        let code = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.hasPrefix(prefix) else { throw HomeError.unsupported }
        let encoded = String(code.dropFirst(prefix.count))
        guard let data = Data(base64Encoded: encoded), data.base64EncodedString() == encoded,
              let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(payload.keys) == ["version", "tasks"],
              let tasks = payload["tasks"] as? [[String: Any]],
              (1...maxTasks).contains(tasks.count) else { throw HomeError.invalid }
        for task in tasks {
            guard Set(task.keys) == ["title", "cycle"],
                  let cycle = task["cycle"] as? [String: Any],
                  Set(cycle.keys) == ["unit", "count", "months"] else { throw HomeError.invalid }
        }
        let decoded = try JSONDecoder().decode(Payload.self, from: data)
        guard decoded.version == 1 else { throw HomeError.unsupported }
        guard decoded.tasks.allSatisfy(\.valid) else { throw HomeError.invalid }
        return decoded.tasks
    }
}

enum Backup {
    static let maxBytes = 120 * 1024 * 1024
    static let mediaLimit = 15 * 1024 * 1024
    static let totalMediaLimit = 80 * 1024 * 1024

    private struct Envelope: Codable {
        let version: Int
        let archive: Archive
        let checksums: [String: String]
        let selectedHome: UUID?
    }

    private static func checksums(_ media: [Media]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: media.map { item in
            (item.id.uuidString, Data(SHA256.hash(data: item.bytes)).base64EncodedString())
        })
    }

    static func encode(_ value: Archive, selectedHome: UUID? = nil) throws -> Data {
        try validate(value)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Envelope(version: 2, archive: value, checksums: checksums(value.media),
                                               selectedHome: selectedHome))
        guard data.count <= maxBytes else { throw HomeError.tooLarge }
        return data
    }

    static func decode(_ bytes: Data) throws -> Archive {
        try decodeWithSelection(bytes).archive
    }

    static func decodeWithSelection(_ bytes: Data) throws -> (archive: Archive, selectedHome: UUID?) {
        guard bytes.count <= maxBytes else { throw HomeError.tooLarge }
        let envelope = try JSONDecoder().decode(Envelope.self, from: bytes)
        guard (1...2).contains(envelope.version) else { throw HomeError.unsupported }
        try validate(envelope.archive)
        guard checksums(envelope.archive.media) == envelope.checksums else { throw HomeError.invalid }
        guard envelope.selectedHome.map({ id in envelope.archive.houses.contains { $0.id == id } }) ?? true
        else { throw HomeError.invalid }
        return (envelope.archive, envelope.selectedHome)
    }

    static func validate(_ value: Archive, mediaQuota: Int? = totalMediaLimit) throws {
        guard value.version == 1 else { throw HomeError.unsupported }
        if let mediaQuota, value.media.reduce(0, { $0 + $1.bytes.count }) > mediaQuota { throw HomeError.tooLarge }
        let homes = Set(value.houses.map(\.id))
        let rooms = Set(value.rooms.map(\.id))
        let items = Set(value.items.map(\.id))
        let media = Set(value.media.map(\.id))
        let contractors = value.contractors ?? []
        let quotes = value.quotes ?? []
        guard Set(contractors.map(\.id)).count == contractors.count, Set(quotes.map(\.id)).count == quotes.count,
              contractors.allSatisfy({ homes.contains($0.homeID) && $0.valid }),
              quotes.allSatisfy({ homes.contains($0.homeID) && $0.valid }) else { throw HomeError.invalid }
        guard !homes.isEmpty, homes.count == value.houses.count, rooms.count == value.rooms.count,
              items.count == value.items.count, media.count == value.media.count,
              Set(value.tasks.map(\.id)).count == value.tasks.count,
              Set(value.log.map(\.id)).count == value.log.count else { throw HomeError.invalid }
        let roomHomes = Dictionary(uniqueKeysWithValues: value.rooms.map { ($0.id, $0.homeID) })
        let itemHomes = Dictionary(uniqueKeysWithValues: value.items.map { ($0.id, $0.homeID) })
        let taskHomes = Dictionary(uniqueKeysWithValues: value.tasks.map { ($0.id, $0.homeID) })
        func linked(_ home: UUID, _ room: UUID?, _ device: UUID?, _ attachments: [UUID] = []) -> Bool {
            homes.contains(home) && (room.map { roomHomes[$0] == home } ?? true)
                && (device.map { itemHomes[$0] == home } ?? true)
                && attachments.allSatisfy(media.contains)
        }
        guard value.rooms.allSatisfy({ homes.contains($0.homeID) }),
              value.items.allSatisfy({ item in
                  linked(item.homeID, item.roomID, item.deviceID, item.media)
                      && (item.extraRoomIDs ?? []).allSatisfy { roomHomes[$0] == item.homeID }
              }),
              value.tasks.allSatisfy({
                  linked($0.homeID, $0.roomID, $0.deviceID) && $0.cycle.valid
                      && $0.leadDays.count <= 8 && $0.leadDays.allSatisfy { (1...365).contains($0) }
              }),
              value.log.allSatisfy({ entry in
                  linked(entry.homeID, entry.roomID, entry.deviceID, entry.media)
                      && (entry.taskID.flatMap { taskHomes[$0] }.map { $0 == entry.homeID } ?? true)
              }),
              value.media.allSatisfy({ !$0.bytes.isEmpty && $0.bytes.count <= mediaLimit && !$0.name.isEmpty }) else {
            throw HomeError.invalid
        }
        try value.validateProjects(roomHomes: roomHomes, homes: homes)
    }
}

extension Archive {
    func detachedCopy(selectedHome: UUID?) -> (archive: Self, selectedHome: UUID?) {
        var copy = self
        var identities: [UUID: UUID] = [:]
        func fresh(_ id: UUID) -> UUID {
            if let value = identities[id] { return value }
            let value = UUID()
            identities[id] = value
            return value
        }
        for i in copy.houses.indices { copy.houses[i].id = fresh(copy.houses[i].id) }
        for i in copy.rooms.indices {
            copy.rooms[i].id = fresh(copy.rooms[i].id)
            copy.rooms[i].homeID = fresh(copy.rooms[i].homeID)
        }
        for i in copy.items.indices {
            copy.items[i].id = fresh(copy.items[i].id)
            copy.items[i].homeID = fresh(copy.items[i].homeID)
            copy.items[i].roomID = copy.items[i].roomID.map(fresh)
            copy.items[i].extraRoomIDs = copy.items[i].extraRoomIDs?.map(fresh)
            copy.items[i].deviceID = copy.items[i].deviceID.map(fresh)
            copy.items[i].media = copy.items[i].media.map(fresh)
        }
        for i in copy.tasks.indices {
            copy.tasks[i].id = fresh(copy.tasks[i].id)
            copy.tasks[i].homeID = fresh(copy.tasks[i].homeID)
            copy.tasks[i].roomID = copy.tasks[i].roomID.map(fresh)
            copy.tasks[i].deviceID = copy.tasks[i].deviceID.map(fresh)
        }
        for i in copy.log.indices {
            copy.log[i].id = fresh(copy.log[i].id)
            copy.log[i].homeID = fresh(copy.log[i].homeID)
            copy.log[i].roomID = copy.log[i].roomID.map(fresh)
            copy.log[i].deviceID = copy.log[i].deviceID.map(fresh)
            copy.log[i].taskID = copy.log[i].taskID.map(fresh)
            copy.log[i].media = copy.log[i].media.map(fresh)
        }
        for i in copy.media.indices { copy.media[i].id = fresh(copy.media[i].id) }
        for i in copy.projects.indices {
            copy.projects[i].id = fresh(copy.projects[i].id)
            copy.projects[i].homeID = fresh(copy.projects[i].homeID)
            copy.projects[i].roomID = copy.projects[i].roomID.map(fresh)
        }
        for i in copy.projectTasks.indices {
            copy.projectTasks[i].id = fresh(copy.projectTasks[i].id)
            copy.projectTasks[i].projectID = fresh(copy.projectTasks[i].projectID)
        }
        for i in copy.projectBudget.indices {
            copy.projectBudget[i].id = fresh(copy.projectBudget[i].id)
            copy.projectBudget[i].projectID = fresh(copy.projectBudget[i].projectID)
            copy.projectBudget[i].entryID = copy.projectBudget[i].entryID.map(fresh)
        }
        for i in copy.projectMilestones.indices {
            copy.projectMilestones[i].id = fresh(copy.projectMilestones[i].id)
            copy.projectMilestones[i].projectID = fresh(copy.projectMilestones[i].projectID)
        }
        copy.contractors = copy.contractors?.map {
            var value = $0
            value.id = fresh(value.id)
            value.homeID = fresh(value.homeID)
            return value
        }
        copy.quotes = copy.quotes?.map {
            var value = $0
            value.id = fresh(value.id)
            value.homeID = fresh(value.homeID)
            return value
        }
        return (copy, selectedHome.flatMap { identities[$0] } ?? copy.houses.first?.id)
    }
}

enum TemplateRegion: String, CaseIterable, Identifiable {
    case northAmerica, japan
    var id: Self { self }
    var title: String { L.t("region." + rawValue) }
    var tasks: [TaskTemplate] {
        let definitions: [(String, Cycle)]
        switch self {
        case .northAmerica:
            definitions = [("hvac", Cycle()), ("gutters", Cycle(unit: .season, months: [4, 10])),
                           ("smoke", Cycle()), ("battery", Cycle(unit: .year)), ("dryer", Cycle(unit: .year)),
                           ("fridge", Cycle(count: 6))]
        case .japan:
            definitions = [("ac", Cycle(unit: .week, count: 2)), ("vent", Cycle(count: 3)),
                           ("drain", Cycle(unit: .week)), ("bath", Cycle()), ("alarm", Cycle(count: 6)),
                           ("replace", Cycle(unit: .year, count: 10))]
        }
        return definitions.map { key, cycle in
            TaskTemplate(title: L.t("template." + key), cycle: cycle, note: L.t("template.note." + key))
        }
    }
}
