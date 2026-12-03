import SwiftUI

struct RenovationEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State var project: RenovationProject
    @State private var amount: String
    @State private var deleting = false
    @FocusState private var typing: Bool

    init(project: RenovationProject) {
        _project = State(initialValue: project)
        _amount = State(initialValue: project.budget.formatted(.number.grouping(.never)))
    }

    private var existing: Bool { model.archive.projects.contains { $0.id == project.id } }

    var body: some View {
        ProjectEditPage(title: L.t(existing ? "project.edit" : "project.new"), saveID: "project-save",
                        allowed: model.ownsHouse, valid: !project.name.cleaned.isEmpty, save: save) {
            LabeledContent(L.t("houses"), value: model.house.name)
            TextField(L.t("project.name"), text: $project.name)
                .focused($typing).submitLabel(.done).onSubmit { typing = false }.accessibilityIdentifier("project-name")
            RoomPicker(homeID: project.homeID, selection: $project.roomID, id: "project-room")
            TextField(L.t("field.notes"), text: $project.notes, axis: .vertical)
            Picker(L.t("project.status"), selection: $project.status) {
                ForEach(RenovationStatus.allCases) { option in Text(option.title).tag(option) }
            }.accessibilityIdentifier("project-status")
                .onChange(of: project.status) { _, status in
                    if status == .completed && project.finished == nil { project.finished = model.day }
                    if status == .active { project.finished = nil }
                }
            ProjectDate(key: "start.date", day: $project.start)
            ProjectDate(key: "end.date", day: $project.end)
            if project.status == .completed {
                DatePicker(L.t("project.actual"), selection: Binding(get: { project.finished?.date ?? model.day.date },
                                                                     set: { project.finished = CivilDay($0) }),
                           in: ...model.day.date, displayedComponents: .date)
            } else if project.status == .archived {
                ProjectDate(key: "project.actual", day: $project.finished)
            }
            TextField(L.t("currency"), text: $project.currency).textInputAutocapitalization(.characters)
                .disabled(model.archive.projectBudget.contains { $0.projectID == project.id && $0.entryID != nil })
            TextField(L.t("project.totalBudget"), text: $amount).keyboardType(.decimalPad)
                .accessibilityIdentifier("project-total-budget")
            if existing, model.ownsHouse {
                Button(L.t("delete"), role: .destructive) { deleting = true }
                    .accessibilityIdentifier("project-delete")
            }
        }
        .alert(L.t("project.delete"), isPresented: $deleting) {
            Button(L.t("delete"), role: .destructive) {
                model.act { try model.deleteProject(project.id); model.panel = nil }
            }
            Button(L.t("cancel"), role: .cancel) {}
        } message: { Text(L.t("project.delete.note")) }
    }

    private func save() {
        project.name = project.name.cleaned
        project.currency = project.currency.cleaned.uppercased()
        guard CurrencyCodes.contains(project.currency), let value = ProjectMoney.parse(amount) else {
            model.notice = L.t("invalid.amount")
            return
        }
        if let start = project.start, project.end.map({ $0 < start }) == true ||
            project.finished.map({ $0 < start }) == true {
            model.notice = L.t("project.invalidDates")
            return
        }
        if project.finished.map({ $0 > model.day }) == true {
            model.notice = L.t("project.futureActual")
            return
        }
        project.budget = value
        model.act { try model.saveProject(project); model.panel = nil }
    }
}

struct RenovationTaskEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State var task: RenovationTask
    @State private var deleting = false

    init(task: RenovationTask) { _task = State(initialValue: task) }

    private var existing: Bool { model.archive.projectTasks.contains { $0.id == task.id } }
    private var count: Int { model.archive.projectTasks.filter { $0.projectID == task.projectID }.count }

    var body: some View {
        ProjectEditPage(title: L.t(existing ? "project.task.edit" : "project.task.add"), saveID: "project-task-save",
                        allowed: model.canEdit, valid: !task.title.cleaned.isEmpty) {
            model.act {
                task.title = task.title.cleaned
                try model.saveProjectTask(task)
                model.panel = nil
            }
        } fields: {
            TextField(L.t("project.task.title"), text: $task.title).submitLabel(.done)
                .accessibilityIdentifier("project-task-title")
            ProjectDate(key: "project.due", day: $task.due)
            ProjectDate(key: "project.actual", day: $task.done)
            if existing {
                let index = ordered.firstIndex(where: { $0.id == task.id }) ?? 0
                Stepper(L.f("project.position", task.order + 1),
                        value: $task.order, in: 0...max(index, count - 1))
            }
            TextField(L.t("field.notes"), text: $task.notes, axis: .vertical)
            if existing, model.canEdit { Button(L.t("delete"), role: .destructive) { deleting = true } }
        }
        .confirmationDialog(L.t("delete.confirm"), isPresented: $deleting, titleVisibility: .visible) {
            Button(L.t("delete"), role: .destructive) {
                model.act { try model.deleteProjectTask(task); model.panel = nil }
            }
        }
        .onAppear {
            if let index = ordered.firstIndex(where: { $0.id == task.id }) { task.order = index }
        }
    }

    private var ordered: [RenovationTask] {
        model.archive.projectTasks.filter { $0.projectID == task.projectID }
            .sorted { ($0.order, $0.id.uuidString) < ($1.order, $1.id.uuidString) }
    }
}

struct RenovationBudgetEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State var item: RenovationBudgetItem
    @State private var estimate: String
    @State private var deleting = false

    init(item: RenovationBudgetItem) {
        _item = State(initialValue: item)
        _estimate = State(initialValue: item.estimate.formatted(.number.grouping(.never)))
    }

    private var project: RenovationProject? { model.projects.first { $0.id == item.projectID } }
    private var existing: Bool { model.archive.projectBudget.contains { $0.id == item.id } }
    private var choices: [LogEntry] {
        guard let project else { return [] }
        let used = Set(model.archive.projectBudget.filter { $0.id != item.id }.compactMap(\.entryID))
        return model.archive.log.filter {
            $0.homeID == project.homeID && $0.currency == project.currency &&
                $0.amount.map { !$0.isNaN && $0 >= 0 } == true && !used.contains($0.id)
        }.sorted { ($0.day, $0.id.uuidString) > ($1.day, $1.id.uuidString) }
    }

    var body: some View {
        ProjectEditPage(title: L.t(existing ? "project.budget.edit" : "project.budget.add"), saveID: "project-budget-save",
                        allowed: model.canEdit, valid: !item.category.cleaned.isEmpty) {
            guard let value = validItem() else { return }
            model.act { try model.saveProjectBudget(value); model.panel = nil }
        } fields: {
            TextField(L.t("project.category"), text: $item.category).submitLabel(.done)
                .accessibilityIdentifier("project-budget-category")
            TextField(L.t("project.estimated"), text: $estimate).keyboardType(.decimalPad)
                .accessibilityIdentifier("project-budget-estimate")
            if let project {
                LabeledContent(L.t("currency"), value: project.currency)
                Picker(L.t("project.expense"), selection: $item.entryID) {
                    Text(L.t("project.noExpense")).tag(nil as UUID?)
                    ForEach(choices) { entry in
                        if let amount = entry.amount {
                            Text(entry.title + " · " + L.money(amount, currency: entry.currency)).tag(Optional(entry.id))
                        }
                    }
                }.accessibilityIdentifier("project-link-expense")
                if let entry = choices.first(where: { $0.id == item.entryID }) {
                    LabeledContent(L.t("project.spent"), value: L.money(entry.amount ?? 0, currency: entry.currency))
                    TextButton(title: L.t("project.expense.edit"), id: "project-expense-edit") {
                        if let value = validItem() { model.presentProjectExpense(entry, budget: value) }
                    }
                } else if model.canEdit {
                    TextButton(title: L.t("project.expense.add"), id: "project-expense-add") {
                        guard let value = validItem() else { return }
                        var entry = LogEntry(homeID: project.homeID, roomID: project.roomID, kind: .expense)
                        entry.currency = project.currency
                        entry.title = value.category
                        model.presentProjectExpense(entry, budget: value)
                    }.disabled(item.category.cleaned.isEmpty)
                }
            }
            TextField(L.t("field.notes"), text: $item.notes, axis: .vertical)
            if existing, model.canEdit { Button(L.t("delete"), role: .destructive) { deleting = true } }
        }
        .confirmationDialog(L.t("delete.confirm"), isPresented: $deleting, titleVisibility: .visible) {
            Button(L.t("delete"), role: .destructive) {
                model.act { try model.deleteProjectBudget(item); model.panel = nil }
            }
        } message: { Text(L.t("project.budget.delete.note")) }
    }

    private func validItem() -> RenovationBudgetItem? {
        guard let value = ProjectMoney.parse(estimate), !item.category.cleaned.isEmpty else {
            model.notice = L.t("invalid.amount")
            return nil
        }
        var draft = item
        draft.category = draft.category.cleaned
        draft.estimate = value
        return draft
    }
}

struct RenovationMilestoneEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State var milestone: RenovationMilestone
    @State private var deleting = false

    init(milestone: RenovationMilestone) { _milestone = State(initialValue: milestone) }

    private var existing: Bool { model.archive.projectMilestones.contains { $0.id == milestone.id } }

    var body: some View {
        ProjectEditPage(title: L.t(existing ? "project.milestone.edit" : "project.milestone.add"), saveID: "project-milestone-save",
                        allowed: model.canEdit, valid: !milestone.title.cleaned.isEmpty) {
            model.act {
                milestone.title = milestone.title.cleaned
                try model.saveProjectMilestone(milestone)
                model.panel = nil
            }
        } fields: {
            TextField(L.t("project.milestone.title"), text: $milestone.title).submitLabel(.done)
                .accessibilityIdentifier("project-milestone-title")
            DatePicker(L.t("project.planned"),
                       selection: Binding(get: { milestone.planned.date }, set: { milestone.planned = CivilDay($0) }),
                       displayedComponents: .date)
            ProjectDate(key: "project.actual", day: $milestone.actual)
            TextField(L.t("field.notes"), text: $milestone.notes, axis: .vertical)
            if existing, model.canEdit { Button(L.t("delete"), role: .destructive) { deleting = true } }
        }
        .confirmationDialog(L.t("delete.confirm"), isPresented: $deleting, titleVisibility: .visible) {
            Button(L.t("delete"), role: .destructive) {
                model.act { try model.deleteProjectMilestone(milestone); model.panel = nil }
            }
        }
    }
}

private struct ProjectEditPage<Fields: View>: View {
    let title: String
    let saveID: String
    let allowed: Bool
    let valid: Bool
    let save: () -> Void
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        EditorPage(title: title, cancelTitle: L.t(allowed ? "cancel" : "close")) {
            VStack(spacing: 0) {
                Form {
                    if !allowed { Label(L.t("share.readOnly"), systemImage: "lock") }
                    Section { fields().disabled(!allowed) }
                }.scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
                if allowed {
                    ActionButton(title: L.t("save"), icon: "checkmark", id: saveID, action: save)
                        .disabled(!valid).padding(.horizontal, 20).padding(.vertical, 7)
                }
            }
        }
    }
}

private struct ProjectDate: View {
    let key: String
    @Binding var day: CivilDay?

    var body: some View {
        Toggle(L.t(key), isOn: Binding(get: { day != nil }, set: { day = $0 ? CivilDay() : nil }))
        if let date = day {
            DatePicker(L.t(key), selection: Binding(get: { date.date }, set: { day = CivilDay($0) }),
                       displayedComponents: .date)
        }
    }
}

private enum ProjectMoney {
    static func parse(_ text: String) -> Decimal? {
        if text.cleaned.isEmpty { return 0 }
        let separator = NSRegularExpression.escapedPattern(for: Locale.current.decimalSeparator ?? ".")
        let pattern = "^[0-9]+(?:\(separator)[0-9]+)?$"
        guard text.cleaned.range(of: pattern, options: .regularExpression) != nil,
              let value = Decimal(string: text.cleaned, locale: .current), value <= 999_999_999_999
        else { return nil }
        return value
    }
}
