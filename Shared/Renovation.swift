import CryptoKit
import Foundation

enum RenovationStatus: String, CaseIterable, Codable, Hashable, Identifiable {
    case active, completed, archived
    var id: Self { self }
    var title: String {
        switch self {
        case .active: L.t("project.active")
        case .completed: L.t("project.completed")
        case .archived: L.t("project.archived")
        }
    }
}

struct RenovationProject: Codable, Identifiable, Equatable {
    var id = UUID()
    var homeID: UUID
    var roomID: UUID?
    var name = ""
    var notes = ""
    var status: RenovationStatus = .active
    var start: CivilDay?
    var end: CivilDay?
    var finished: CivilDay?
    var currency = Locale.current.currency?.identifier ?? "USD"
    var budget: Decimal = 0
}

struct RenovationTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var projectID: UUID
    var title = ""
    var order = 0
    var due: CivilDay?
    var done: CivilDay?
    var notes = ""
}

struct RenovationBudgetItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var projectID: UUID
    var category = ""
    var notes = ""
    var estimate: Decimal = 0
    var entryID: UUID?
}

struct RenovationMilestone: Codable, Identifiable, Equatable {
    var id = UUID()
    var projectID: UUID
    var title = ""
    var planned = CivilDay()
    var actual: CivilDay?
    var notes = ""
}

struct RenovationSummary {
    struct Event: Identifiable {
        let id: String
        let title: String
        let planned: CivilDay?
        let actual: CivilDay?
        let milestone: RenovationMilestone?
        let task: RenovationTask?

        var date: CivilDay { planned ?? actual ?? CivilDay() }
        func overdue(on day: CivilDay) -> Bool { actual == nil && planned.map { $0 < day } == true }
    }

    let project: RenovationProject
    let tasks: [RenovationTask]
    let items: [RenovationBudgetItem]
    let milestones: [RenovationMilestone]
    let expenses: [UUID: LogEntry]

    init(_ project: RenovationProject, archive: Archive) {
        self.project = project
        tasks = archive.projectTasks.filter { $0.projectID == project.id }
            .sorted { ($0.order, $0.id.uuidString) < ($1.order, $1.id.uuidString) }
        items = archive.projectBudget.filter { $0.projectID == project.id }
        milestones = archive.projectMilestones.filter { $0.projectID == project.id }
        let ids = Set(items.compactMap(\.entryID))
        expenses = Dictionary(uniqueKeysWithValues: archive.log.filter { ids.contains($0.id) }.map { ($0.id, $0) })
    }

    var completed: Int { tasks.filter { $0.done != nil }.count }
    var progress: Double { tasks.isEmpty ? 0 : Double(completed) / Double(tasks.count) }
    var estimated: Decimal { items.reduce(0) { $0 + $1.estimate } }
    var spent: Decimal { expenses.values.reduce(0) { $0 + ($1.amount ?? 0) } }
    var remaining: Decimal { project.budget - spent }
    var timeline: [Event] {
        let markers = milestones.map {
            Event(id: "m-" + $0.id.uuidString, title: $0.title, planned: $0.planned,
                  actual: $0.actual, milestone: $0, task: nil)
        }
        let dated = tasks.filter { $0.due != nil || $0.done != nil }.map {
            Event(id: "t-" + $0.id.uuidString, title: $0.title, planned: $0.due,
                  actual: $0.done, milestone: nil, task: $0)
        }
        return (markers + dated).sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    func money(_ amount: Decimal) -> String {
        L.money(amount, currency: project.currency)
    }
}

extension L {
    static func money(_ amount: Decimal, currency: String) -> String {
        amount.formatted(.currency(code: currency))
    }
}

extension Archive {
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        version = try data.decode(Int.self, forKey: .version)
        houses = try data.decode([House].self, forKey: .houses)
        rooms = try data.decode([Room].self, forKey: .rooms)
        items = try data.decode([ArchiveItem].self, forKey: .items)
        tasks = try data.decode([CareTask].self, forKey: .tasks)
        log = try data.decode([LogEntry].self, forKey: .log)
        media = try data.decode([Media].self, forKey: .media)
        projects = try data.decodeIfPresent([RenovationProject].self, forKey: .projects) ?? []
        projectTasks = try data.decodeIfPresent([RenovationTask].self, forKey: .projectTasks) ?? []
        projectBudget = try data.decodeIfPresent([RenovationBudgetItem].self, forKey: .projectBudget) ?? []
        projectMilestones = try data.decodeIfPresent([RenovationMilestone].self, forKey: .projectMilestones) ?? []
        contractors = try data.decodeIfPresent([LocalContractor].self, forKey: .contractors)
        quotes = try data.decodeIfPresent([ServiceQuote].self, forKey: .quotes)
    }

    func project(for entryID: UUID) -> RenovationProject? {
        guard let id = projectBudget.first(where: { $0.entryID == entryID })?.projectID else { return nil }
        return projects.first { $0.id == id }
    }

    mutating func detachExpense(_ id: UUID) {
        for index in projectBudget.indices where projectBudget[index].entryID == id {
            projectBudget[index].entryID = nil
        }
    }

    mutating func removeProject(_ id: UUID) {
        projects.removeAll { $0.id == id }
        projectTasks.removeAll { $0.projectID == id }
        projectBudget.removeAll { $0.projectID == id }
        projectMilestones.removeAll { $0.projectID == id }
    }

    func validateProjects(roomHomes: [UUID: UUID], homes: Set<UUID>) throws {
        func unique<T: Identifiable>(_ values: [T]) -> Bool { Set(values.map(\.id)).count == values.count }
        func present(_ value: String) -> Bool { !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        func validMoney(_ value: Decimal) -> Bool { !value.isNaN && value >= 0 }
        guard unique(projects), unique(projectTasks), unique(projectBudget), unique(projectMilestones),
              projects.allSatisfy({ project in
                  homes.contains(project.homeID) && present(project.name) && validMoney(project.budget)
                      && CurrencyCodes.contains(project.currency)
                      && (project.roomID.map { roomHomes[$0] == project.homeID } ?? true)
                      && (project.start.flatMap { start in project.end.map { $0 >= start } } ?? true)
                      && (project.start.flatMap { start in project.finished.map { $0 >= start } } ?? true)
                      && (project.status != .completed || project.finished != nil)
                      && (project.status != .active || project.finished == nil)
              }) else { throw HomeError.invalid }
        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        let entries = Dictionary(uniqueKeysWithValues: log.map { ($0.id, $0) })
        let expenseIDs = projectBudget.compactMap(\.entryID)
        guard Set(expenseIDs).count == expenseIDs.count,
              projectTasks.allSatisfy({ projectsByID[$0.projectID] != nil && present($0.title) && $0.order >= 0 }),
              projectMilestones.allSatisfy({ projectsByID[$0.projectID] != nil && present($0.title) }),
              projectBudget.allSatisfy({ item in
                  guard let project = projectsByID[item.projectID], present(item.category), validMoney(item.estimate)
                  else { return false }
                  guard let id = item.entryID else { return true }
                  guard let entry = entries[id], let amount = entry.amount else { return false }
                  return entry.homeID == project.homeID && entry.currency == project.currency && validMoney(amount)
              }) else { throw HomeError.invalid }
    }
}

enum CompletionID {
    static func make(home: UUID, task: UUID, occurrence: CivilDay) -> UUID {
        let key = "\(home.uuidString)/\(task.uuidString)/\(occurrence.year)-\(occurrence.month)-\(occurrence.day)"
        return StableID.make(key)
    }
}

enum StableID {
    static func make(_ key: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

let CurrencyCodes = Set(Locale.Currency.isoCurrencies.map(\.identifier))
