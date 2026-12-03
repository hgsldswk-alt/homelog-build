import SwiftUI

struct RenovationList: View {
    @EnvironmentObject private var model: HomeModel
    @EnvironmentObject private var purchases: Purchases
    @State private var filter: RenovationStatus = .active

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(model.house.name, systemImage: "house").font(.subheadline.weight(.semibold))
                    Text(L.f("project.activeCount", model.projects.filter { $0.status == .active }.count))
                        .font(.system(size: 27, weight: .bold, design: .rounded))
                        .accessibilityIdentifier("projects-overview")
                }
                .foregroundStyle(Palette.forest).frame(maxWidth: .infinity, alignment: .leading)
                .padding(16).background(LinearGradient(colors: [Palette.mist, .white], startPoint: .topLeading,
                                                       endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))

                RenovationSyncNote()
                Picker(L.t("project.status"), selection: $filter) {
                    ForEach(RenovationStatus.allCases) { status in Text(status.title).tag(status) }
                }.pickerStyle(.segmented).accessibilityIdentifier("project-filter")

                let matching = model.projects.filter { $0.status == filter }
                    .sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
                if matching.isEmpty {
                    EmptyIllustration(title: L.t("project.empty"), image: "heroHouse")
                        .card().accessibilityIdentifier("projects-empty")
                }
                ForEach(matching) { project in
                    let summary = RenovationSummary(project, archive: model.archive)
                    VStack(spacing: 0) {
                        Button { model.openProject(project.id) } label: {
                            IconRow(title: project.name, subtitle: L.f("project.progress", summary.completed, summary.tasks.count),
                                    icon: "hammer", color: Palette.clay)
                        }.buttonStyle(.plain).accessibilityIdentifier("project-row-" + project.id.uuidString)
                        if filter == .active, model.canEdit, let next = summary.tasks.first(where: { $0.done == nil }) {
                            Divider().padding(.horizontal, 12)
                            Button {
                                model.act { try model.toggleProjectTask(next) }
                            } label: {
                                IconRow(title: next.title, subtitle: L.t("project.completeNext"), icon: "circle",
                                        color: Palette.green, chevron: false)
                            }.buttonStyle(.plain).accessibilityIdentifier("project-quick-check-" + next.id.uuidString)
                        }
                    }.card()
                }
                if model.ownsHouse {
                    if !model.canAddProject && !purchases.entitlement.hasPro {
                        Text(L.t("project.limit")).font(.footnote).foregroundStyle(Palette.muted)
                            .accessibilityIdentifier("project-limit")
                    }
                    ActionButton(title: L.t("project.new"), icon: "plus", id: "project-add", action: model.createProject)
                }
            }.page()
        }.background(Palette.paper).homeBack()
            .navigationTitle(L.t("projects")).navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("renovation-list")
    }
}

struct RenovationSyncNote: View {
    @EnvironmentObject private var model: HomeModel

    var body: some View {
        if !model.canEdit {
            note("share.readOnly", icon: "lock", id: "project-read-only")
        } else if !model.ownsHouse {
            note("project.guest", icon: "person.2", id: "project-guest")
        }
        if model.share != nil &&
            (model.cloudIssueHomes.contains(model.house.id) || model.share?.pending.isEmpty == false ||
             model.share?.conflicts.isEmpty == false || model.shareAccount == .unavailable) {
            Button { model.present(.sharing) } label: {
                note(model.cloudIssueHomes.contains(model.house.id) || model.shareAccount == .unavailable
                     ? "share.failed" : model.share?.conflicts.isEmpty == false ? "share.conflict" : "share.pending",
                     icon: "icloud", id: "project-sync-note")
            }.buttonStyle(.plain)
        }
    }

    private func note(_ key: String, icon: String, id: String) -> some View {
        IconRow(title: L.t(key), icon: icon, color: Palette.mustard, chevron: false)
            .card().accessibilityIdentifier(id)
    }
}

private enum RenovationSection: String, CaseIterable, Identifiable {
    case checklist, budget, timeline
    var id: Self { self }
    var title: String {
        switch self {
        case .checklist: L.t("checklist")
        case .budget: L.t("project.budget")
        case .timeline: L.t("project.timeline")
        }
    }
}

struct RenovationDetail: View {
    @EnvironmentObject private var model: HomeModel
    @EnvironmentObject private var purchases: Purchases
    @State private var section: RenovationSection = .checklist
    let id: UUID

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let project = model.projects.first(where: { $0.id == id }) {
                    let summary = RenovationSummary(project, archive: model.archive)
                    overview(summary)
                    RenovationSyncNote()
                    Picker(L.t("details"), selection: $section) {
                        ForEach(RenovationSection.allCases) { value in Text(value.title).tag(value) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("project-section")
                    switch section {
                    case .checklist: checklist(summary)
                    case .budget: budget(summary)
                    case .timeline: timeline(summary)
                    }
                    exports(summary)
                } else {
                    EmptyIllustration(title: L.t("error.missing"), image: "heroHouse")
                }
            }.page()
        }.background(Palette.paper).homeBack()
            .navigationTitle(L.t("project.detail")).navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("renovation-detail")
    }

    private func overview(_ summary: RenovationSummary) -> some View {
        let project = summary.project
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                StatusPill(title: project.status.title)
                Spacer()
                if model.ownsHouse {
                    IconButton(label: L.t("edit"), icon: "pencil", id: "project-edit") {
                        model.present(.project(project))
                    }
                }
            }
            Text(project.name).font(.title2.bold())
            if let room = project.roomID { Text(model.archive.roomName(room)).font(.subheadline) }
            if !project.notes.isEmpty { Text(project.notes).font(.subheadline) }
            let plans = [project.start?.formatted, project.end?.formatted].compactMap { $0 }.joined(separator: " – ")
            if !plans.isEmpty { Text(L.t("project.planned") + " · " + plans).font(.caption) }
            if let finished = project.finished { Text(L.t("project.actual") + " · " + finished.formatted).font(.caption) }
            ProgressView(value: summary.progress)
                .accessibilityLabel(L.f("project.progress", summary.completed, summary.tasks.count))
            Text(L.f("project.progress", summary.completed, summary.tasks.count)).font(.caption)
                .accessibilityIdentifier("project-progress")
            Text(summary.money(summary.spent)).font(.system(size: 27, weight: .bold, design: .rounded))
            Text(L.t("project.spent")).font(.caption)
        }
        .foregroundStyle(Palette.forest).frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).background(LinearGradient(colors: [Palette.mist, .white], startPoint: .topLeading,
                                               endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))
    }

    private func checklist(_ summary: RenovationSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if summary.tasks.isEmpty {
                EmptyIllustration(title: L.t("project.tasks.empty"), image: "heroHouse").card()
            }
            ForEach(summary.tasks) { task in
                HStack(spacing: 2) {
                    if model.canEdit {
                        IconButton(label: L.t(task.done == nil ? "complete" : "undo"),
                                   icon: task.done == nil ? "circle" : "checkmark.circle.fill",
                                   id: "project-check-" + task.id.uuidString) {
                            model.act { try model.toggleProjectTask(task) }
                        }.padding(.leading, 8)
                        .accessibilityValue(L.t(task.done == nil ? "project.openTask" : "completed"))
                    }
                    Button { model.present(.projectTask(task)) } label: {
                        IconRow(title: task.title,
                                subtitle: task.done?.formatted ?? task.due?.formatted ?? task.notes,
                                icon: task.done == nil ? "list.bullet" : "checkmark.seal", color: Palette.green)
                    }.buttonStyle(.plain).accessibilityIdentifier("project-task-" + task.id.uuidString)
                }.card()
            }
            if model.canEdit {
                ActionButton(title: L.t("project.task.add"), icon: "plus", id: "project-task-add") {
                    model.present(.projectTask(RenovationTask(projectID: id, order: summary.tasks.count)))
                }
            }
        }
    }

    private func budget(_ summary: RenovationSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                total("project.totalBudget", value: summary.money(summary.project.budget))
                total("project.estimated", value: summary.money(summary.estimated))
                total("project.spent", value: summary.money(summary.spent))
                total("project.remaining", value: summary.money(summary.remaining))
                if summary.remaining < 0 {
                    StatusPill(title: L.t("project.overBudget"), color: Palette.brick)
                        .accessibilityIdentifier("project-over-budget")
                }
            }.padding(14).card()
            if summary.items.isEmpty {
                EmptyIllustration(title: L.t("project.budget.empty"), image: "heroHouse").card()
            }
            ForEach(summary.items) { item in
                let actual = item.entryID.flatMap { summary.expenses[$0]?.amount }
                Button { model.present(.projectBudget(item)) } label: {
                    IconRow(title: item.category, subtitle: L.f("project.budgetLine", summary.money(item.estimate),
                                                                  actual.map { summary.money($0) } ?? L.t("project.noExpense")),
                            icon: "receipt", color: Palette.blue)
                }.buttonStyle(.plain).card().accessibilityIdentifier("project-budget-item-" + item.id.uuidString)
            }
            if model.canEdit {
                ActionButton(title: L.t("project.budget.add"), icon: "plus", id: "project-budget-add") {
                    model.present(.projectBudget(RenovationBudgetItem(projectID: id)))
                }
            }
        }
    }

    private func total(_ key: String, value: String) -> some View {
        HStack {
            Text(L.t(key)).foregroundStyle(Palette.muted)
            Spacer()
            Text(value).font(.subheadline.monospacedDigit().bold())
        }.font(.subheadline)
    }

    private func timeline(_ summary: RenovationSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if summary.timeline.isEmpty {
                EmptyIllustration(title: L.t("project.timeline.empty"), image: "heroHouse").card()
            }
            ForEach(summary.timeline) { event in
                Button {
                    if let marker = event.milestone { model.present(.projectMilestone(marker)) }
                    if let task = event.task { model.present(.projectTask(task)) }
                } label: {
                    HStack {
                        IconRow(title: event.title, subtitle: dates(event),
                                icon: event.milestone == nil ? "checklist" : "flag",
                                color: event.overdue(on: model.day) ? Palette.brick : Palette.mustard, chevron: false)
                        if event.overdue(on: model.day) {
                            StatusPill(title: L.t("project.overdue"), color: Palette.brick).padding(.trailing, 10)
                        }
                    }
                }.buttonStyle(.plain).card().accessibilityIdentifier("project-event-" + event.id)
            }
            if model.canEdit {
                ActionButton(title: L.t("project.milestone.add"), icon: "flag.badge.plus", id: "project-milestone-add") {
                    model.present(.projectMilestone(RenovationMilestone(projectID: id, planned: model.day)))
                }
            }
        }
    }

    private func dates(_ event: RenovationSummary.Event) -> String {
        [event.planned.map { L.t("project.planned") + " · " + $0.formatted },
         event.actual.map { L.t("project.actual") + " · " + $0.formatted }]
            .compactMap { $0 }.joined(separator: "\n")
    }

    private func exports(_ summary: RenovationSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let text = [
                summary.project.name, summary.project.status.title,
                L.f("project.progress", summary.completed, summary.tasks.count),
                L.t("project.totalBudget") + " · " + summary.money(summary.project.budget),
                L.t("project.spent") + " · " + summary.money(summary.spent)
            ].joined(separator: "\n")
            ShareLink(item: text) {
                IconRow(title: L.t("project.shareSummary"), icon: "square.and.arrow.up")
            }.buttonStyle(.plain).card().accessibilityIdentifier("project-share")
            Button {
                model.present(purchases.entitlement.hasPro ? .projectPDF(id) : .paywall)
            } label: {
                IconRow(title: L.t("project.pdf"), icon: "doc.text", color: Palette.blue)
            }.buttonStyle(.plain).card().accessibilityIdentifier("project-pdf")
        }
    }
}
