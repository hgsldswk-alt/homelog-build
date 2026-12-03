import Foundation

enum HomeError: LocalizedError, Equatable {
    case invalid, unsupported, premium, duplicate, missing, tooLarge, readOnly, shareConflict, shareChanged, shareTooLarge
    var errorDescription: String? {
        switch self {
        case .invalid: L.t("error.invalid")
        case .unsupported: L.t("error.version")
        case .premium: L.t("upgrade")
        case .duplicate: L.t("error.duplicate")
        case .missing: L.t("error.missing")
        case .tooLarge: L.t("error.size")
        case .readOnly: L.t("share.readOnly")
        case .shareConflict: L.t("share.conflict.saved")
        case .shareChanged: L.t("share.latestChanged")
        case .shareTooLarge: L.t("share.record.tooLarge")
        }
    }
}

enum ItemKind: String, Codable, CaseIterable, Identifiable {
    case appliance, filter, bulb, paint
    var id: Self { self }
    var title: String { L.t("item." + rawValue) }
    var icon: String {
        switch self {
        case .appliance: "air.conditioner.horizontal"
        case .filter: "line.3.horizontal.decrease"
        case .bulb: "lightbulb"
        case .paint: "paintbrush.pointed"
        }
    }

    var fields: [ItemField] {
        switch self {
        case .appliance: [.location, .brand, .model, .serial, .size, .bulbModel, .manual, .notes]
        case .filter: [.location, .brand, .model, .size, .unit, .measurement, .merv, .notes]
        case .bulb: [.location, .brand, .model, .bulbModel, .size, .base, .watts, .lumens, .kelvin, .dimming, .notes]
        case .paint: [.location, .brand, .series, .code, .sheen, .notes]
        }
    }
}

enum ItemField: String, Codable, CaseIterable, Identifiable {
    case location, brand, model, serial, size, unit, measurement, merv, base, bulbModel
    case watts, lumens, kelvin, dimming, series, code, sheen, manual, notes
    var id: Self { self }
    var title: String { L.t("field." + rawValue) }
}

struct House: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var address = ""
    var owner = ""
    var contact = ""
    var building: BuildingType? = nil
}

enum BuildingType: String, Codable, CaseIterable, Identifiable {
    case detached, apartment
    var id: Self { self }
    var title: String { L.t("building." + rawValue) }
}

struct Room: Codable, Identifiable, Equatable {
    var id = UUID()
    var homeID: UUID
    var name: String
}

struct ArchiveItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var homeID: UUID
    var roomID: UUID?
    var deviceID: UUID?
    var extraRoomIDs: [UUID]? = nil
    var kind: ItemKind
    var name: String
    var fields: [ItemField: String] = [:]
    var purchase: CivilDay?
    var installed: CivilDay?
    var warranty: CivilDay?
    var color: UInt32 = 0xEEE7D7
    var archived = false
    var media: [UUID] = []

    subscript(_ field: ItemField) -> String {
        get { fields[field, default: ""] }
        set { fields[field] = newValue }
    }
}

enum RecordKind: String, Codable, CaseIterable, Identifiable {
    case repair, maintenance, expense
    var id: Self { self }
    var title: String { L.t("record." + rawValue) }
    var icon: String {
        switch self {
        case .repair: "wrench.adjustable"
        case .maintenance: "checkmark.seal"
        case .expense: "receipt"
        }
    }
}

struct LogEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var homeID: UUID
    var roomID: UUID?
    var deviceID: UUID?
    var taskID: UUID?
    var kind: RecordKind = .repair
    var day = CivilDay()
    var title = ""
    var vendor = ""
    var vendorContact: String? = nil
    var notes = ""
    var amount: Decimal?
    var currency = Locale.current.currency?.identifier ?? "USD"
    var media: [UUID] = []
}

struct Media: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var bytes: Data

    static let storageKey = CodingUserInfoKey(rawValue: "HomeLog.mediaStorage")!
    private enum CodingKeys: String, CodingKey { case id, name, bytes, blob }

    init(id: UUID = UUID(), name: String, bytes: Data) {
        self.id = id
        self.name = name
        self.bytes = bytes
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        if let read = decoder.userInfo[Self.storageKey] as? (String, UUID) throws -> Data,
           let blob = try values.decodeIfPresent(String.self, forKey: .blob) {
            bytes = try read(blob, id)
        } else {
            bytes = try values.decode(Data.self, forKey: .bytes)
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        if let write = encoder.userInfo[Self.storageKey] as? (Media) throws -> String {
            try values.encode(write(self), forKey: .blob)
        } else {
            try values.encode(bytes, forKey: .bytes)
        }
    }
}

enum CycleUnit: String, Codable, CaseIterable, Identifiable {
    case day, week, month, year, season
    var id: Self { self }
    var title: String { L.t("cycle." + rawValue) }
}

struct Cycle: Codable, Equatable, Hashable {
    var unit: CycleUnit = .month
    var count = 1
    var months: [Int] = []

    var valid: Bool {
        (1...365).contains(count) && (unit == .season
            ? !months.isEmpty && months.count <= 12 && Set(months).count == months.count
                && months.allSatisfy { (1...12).contains($0) }
            : months.isEmpty)
    }

    var title: String {
        if unit == .season {
            let months = Calendar(identifier: .gregorian).shortMonthSymbols
            return self.months.sorted().map { months[$0 - 1] }.joined(separator: " · ")
        }
        return count == 1 ? L.t("every.one." + unit.rawValue) : L.f("every." + unit.rawValue, count)
    }

    func next(after day: CivilDay) -> CivilDay {
        guard valid else { return day }
        switch unit {
        case .day: return day.adding(.day, count)
        case .week: return day.adding(.day, count * 7)
        case .month: return day.adding(.month, count)
        case .year: return day.adding(.year, count)
        case .season:
            for year in day.year...min(day.year + 1, 9999) {
                for month in months.sorted() {
                    if let date = CivilDay(year: year, month: month, day: 1), date > day { return date }
                }
            }
            return day
        }
    }
}

struct CareTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var homeID: UUID
    var roomID: UUID?
    var deviceID: UUID?
    var title: String
    var cycle = Cycle()
    var due = CivilDay()
    var lastDone: CivilDay?
    var lastSkipped: CivilDay?
    var snoozeUntil: Date?
    var enabled = true
    var reminders = true
    var leadDays: [Int] = []
    var art: String?
}

struct CareChange: Equatable {
    let before: CareTask
    let after: CareTask
    let entry: LogEntry?
}

struct Archive: Codable, Equatable {
    enum CodingKeys: String, CodingKey {
        case version, houses, rooms, items, tasks, log, media, projects, projectTasks, projectBudget, projectMilestones, contractors, quotes
    }

    var version = 1
    var houses: [House] = []
    var rooms: [Room] = []
    var items: [ArchiveItem] = []
    var tasks: [CareTask] = []
    var log: [LogEntry] = []
    var media: [Media] = []
    var projects: [RenovationProject] = []
    var projectTasks: [RenovationTask] = []
    var projectBudget: [RenovationBudgetItem] = []
    var projectMilestones: [RenovationMilestone] = []
    var contractors: [LocalContractor]? = nil
    var quotes: [ServiceQuote]? = nil

    func completionID(for task: CareTask) -> UUID {
        let id = CompletionID.make(home: task.homeID, task: task.id, occurrence: task.due)
        if log.contains(where: { $0.id == id && $0.taskID == task.id && $0.homeID == task.homeID &&
            $0.kind == .maintenance && $0.day < task.due && $0.day == task.lastDone }) {
            return StableID.make("maintenance/recovered/\(id.uuidString)")
        }
        return id
    }

    mutating func complete(_ id: UUID, occurrence: CivilDay, on day: CivilDay,
                           today: CivilDay = CivilDay()) throws -> CareChange {
        guard let index = tasks.firstIndex(where: { $0.id == id && $0.enabled && $0.due == occurrence }),
              day <= today, tasks[index].lastDone.map({ day > $0 }) ?? true else { throw HomeError.duplicate }
        let before = tasks[index]
        var after = before
        var entry = LogEntry(homeID: before.homeID, roomID: before.roomID, deviceID: before.deviceID,
                             taskID: id, kind: .maintenance, day: day, title: before.title)
        entry.id = completionID(for: before)
        guard !log.contains(where: { $0.id == entry.id }) else { throw HomeError.duplicate }
        entry.currency = Locale.current.currency?.identifier ?? "USD"
        after.lastDone = day
        after.snoozeUntil = nil
        let scheduledFrom = before.cycle.unit == .season ? max(day, occurrence) : day
        let next = before.cycle.next(after: scheduledFrom)
        after.due = next > occurrence ? next : before.cycle.next(after: occurrence)
        guard after.due > max(day, occurrence) else { throw HomeError.invalid }
        tasks[index] = after
        log.append(entry)
        return CareChange(before: before, after: after, entry: entry)
    }

    mutating func skip(_ id: UUID, occurrence: CivilDay, today: CivilDay) throws -> CareChange {
        guard let index = tasks.firstIndex(where: { $0.id == id && $0.enabled && $0.due == occurrence }) else {
            throw HomeError.missing
        }
        let before = tasks[index]
        var after = before
        after.lastSkipped = occurrence
        after.snoozeUntil = nil
        after.due = before.cycle.next(after: max(occurrence, today))
        guard after.due > occurrence else { throw HomeError.invalid }
        tasks[index] = after
        return CareChange(before: before, after: after, entry: nil)
    }

    mutating func undo(_ change: CareChange) throws {
        guard let index = tasks.firstIndex(where: { $0 == change.after }) else { throw HomeError.missing }
        if let entry = change.entry {
            guard let logIndex = log.firstIndex(of: entry) else { throw HomeError.missing }
            log.remove(at: logIndex)
        }
        tasks[index] = change.before
    }

    func roomName(_ id: UUID?) -> String {
        rooms.first(where: { $0.id == id })?.name ?? L.t("no.room")
    }

    func consecutiveMonths(through today: CivilDay, homeID: UUID? = nil) -> Int {
        let months = Set(log.filter { $0.kind == .maintenance && $0.day <= today && (homeID == nil || $0.homeID == homeID) }
            .map { $0.day.year * 12 + $0.day.month - 1 })
        let current = today.year * 12 + today.month - 1
        var month = months.contains(current) ? current : current - 1
        var count = 0
        while months.contains(month) { count += 1; month -= 1 }
        return count
    }

    func reachedYear(through today: CivilDay, homeID: UUID? = nil) -> Bool {
        let dates = log.filter { $0.kind == .maintenance && $0.day <= today && (homeID == nil || $0.homeID == homeID) }.map(\.day)
        guard let first = dates.min(), let last = dates.max(), last >= first.adding(.year, 1) else { return false }
        return Set(dates.map { ($0.month - 1) / 3 }).count >= 4
    }
}
