import SwiftUI
import UIKit

struct TodayView: View {
    @EnvironmentObject private var model: HomeModel
    @Environment(\.openURL) private var openURL
    @State private var options: CareTask?
    @State private var actual = Date()
    @State private var showActual = false

    private var monthly: [LogEntry] {
        model.archive.log.filter {
            $0.homeID == model.house.id && $0.taskID != nil && $0.kind == .maintenance &&
                $0.day.year == model.day.year && $0.day.month == model.day.month
        }.sorted { $0.day > $1.day }
    }

    private func monthCompleted(next: CareTask) -> Bool {
        let monthStart = model.day.adding(.day, 1 - model.day.day)
        let nextMonth = monthStart.adding(.month, 1)
        guard next.due >= nextMonth, next.due > model.day else { return false }
        let tasks = model.tasks.filter(\.enabled)
        let completed = monthStart...model.day
        let dueThisMonth = monthStart..<nextMonth
        return tasks.contains { $0.lastDone.map(completed.contains) == true }
            && !tasks.contains { $0.lastSkipped.map(dueThisMonth.contains) == true }
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView { contents }
                .onChange(of: options?.id) { _, value in
                    if value != nil { scroll.scrollTo("today-options", anchor: .center) }
                }
        }
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityIdentifier("today-scroll")
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 15) {
            header
            if let next = model.due.first {
                VStack(alignment: .leading, spacing: 8) {
                    HeroCard(task: next, today: model.day, room: model.archive.roomName(next.roomID),
                             monthCompleted: monthCompleted(next: next), editable: model.canEdit) {
                        if model.complete(next) { options = nil }
                    } more: { openOptions(next) } add: { addEntry() }
                }
            } else {
                VStack(spacing: 5) {
                    EmptyIllustration(title: L.t("tasks.empty"), image: "heroHouse")
                    ActionButton(title: L.t("apply.template"), icon: "calendar.badge.plus", id: "apply-template") {
                        model.present(.checklist(.northAmerica))
                    }.disabled(!model.canEdit)
                    ActionButton(title: L.t("add.entry"), icon: "plus", id: "quick-log", primary: false, action: addEntry)
                        .disabled(!model.canEdit)
                }.padding(14).card()
            }
            if model.notificationsDenied && (!model.warranties.isEmpty || model.tasks.contains(where: { $0.enabled && $0.reminders })) {
                notificationSettings
            }
            if let task = options { taskOptions(task) }
            if let warranty = model.warranties.first {
                Button { model.go(.warranty) } label: {
                    IconRow(title: L.t("warranty.reminder"), subtitle: L.f("warranty.notification", warranty.item.name, warranty.expires.formatted),
                            icon: "shield.lefthalf.filled", color: Palette.mustard)
                }.buttonStyle(.plain).card().accessibilityIdentifier("warranty-due-banner")
            }
            Button { model.go(.renovations) } label: {
                IconRow(title: L.t("projects"), icon: "hammer", color: Palette.clay)
            }.buttonStyle(.plain).card().accessibilityIdentifier("tile-renovation")
            quickLinks
            careTools
            month
            milestone
            Button { model.go(.tasks) } label: {
                IconRow(title: L.t("all.tasks"), icon: "calendar", color: Palette.green)
            }.buttonStyle(.plain).card().accessibilityIdentifier("all-tasks")
        }.page()
    }

    private var careTools: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            IconTile(title: L.t("care.calendar"), icon: "calendar", color: Palette.blue, id: "tile-calendar") { model.go(.calendar) }
            IconTile(title: L.t("suggest.title"), icon: "list.bullet.clipboard", color: Palette.green, id: "tile-suggestions") { model.go(.suggestions) }
            IconTile(title: L.t("fault.title"), icon: "wrench.and.screwdriver", color: Palette.clay, id: "tile-fault") { model.go(.fault) }
        }
    }

    private var notificationSettings: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            HStack(spacing: 8) {
                Image("emptyStateWrenchSticker").resizable().scaledToFit()
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                Text(L.t("notifications.settings.banner"))
                    .font(.caption.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 12)
            .background(Color(rgb: 0xEFEFED), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("notification-settings")
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Button {
                    model.present(.settings)
                } label: {
                    HStack(spacing: 7) {
                        Text(model.house.name).font(.largeTitle.bold())
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("current-house")
                Text(model.day.date.formatted(.dateTime.month().day().weekday(.wide)))
                    .font(.subheadline).foregroundStyle(Palette.muted)
                if !model.ownsHouse { StatusPill(title: L.t(model.canEdit ? "share.received" : "share.readOnly")) }
            }
            Spacer()
            IconButton(label: L.t("settings"), icon: "gearshape", id: "today-settings") { model.present(.settings) }
        }
        .foregroundStyle(Palette.ink)
    }

    private var quickLinks: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionTitle(title: L.t("house.archive"))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                IconTile(title: L.t("rooms"), icon: "door.left.hand.closed", color: Palette.clay, id: "tile-rooms") { model.go(.rooms) }
                IconTile(title: L.t("devices"), icon: ItemKind.appliance.icon, color: Palette.green, id: "tile-devices") { model.go(.browse(.appliance)) }
                IconTile(title: L.t("paint"), icon: "paintbrush.pointed", color: Palette.mustard, id: "tile-paint") { model.go(.paint) }
                IconTile(title: L.t("warranty"), icon: "shield.lefthalf.filled", color: Palette.blue, id: "tile-warranty") { model.go(.warranty) }
                IconTile(title: L.t("supplies"), icon: "lightbulb", color: Palette.green, id: "tile-supplies") { model.go(.supplies) }
                IconTile(title: L.t("record.repair"), icon: "wrench.adjustable", color: Palette.brick, id: "tile-repair") {
                    model.logFilter = .repair
                    model.tab = .log
                }
            }
        }
    }

    private var month: some View {
        VStack(alignment: .leading, spacing: 8) {
            let month = model.due.filter { $0.due.year == model.day.year && $0.due.month == model.day.month }
            SectionTitle(title: L.t("this.month"), detail: L.f("monthly.progress", monthly.count, monthly.count + month.count))
            if !monthly.isEmpty || !model.due.isEmpty {
                VStack(spacing: 7) {
                    if let entry = monthly.first {
                        timelineRow {
                            IconRow(title: entry.title, subtitle: entry.day.formatted + " · " + L.t("completed"),
                                    icon: "checkmark", color: Palette.blue, chevron: false)
                        }
                    }
                    ForEach(model.due.prefix(2)) { task in
                        timelineRow {
                            HStack(spacing: 0) {
                                Button { openOptions(task) } label: {
                                    IconRow(title: task.title, subtitle: task.due.formatted + " · " + model.archive.roomName(task.roomID),
                                            icon: "calendar", color: task.due < model.day ? Palette.brick : Palette.mustard, chevron: false)
                                }.buttonStyle(.plain).accessibilityIdentifier("upcoming-" + task.id.uuidString)
                                IconButton(label: L.t("complete"), icon: "checkmark", id: "complete-" + task.id.uuidString) {
                                    if model.complete(task) { options = nil }
                                }.disabled(!model.canEdit).padding(.trailing, 8)
                            }
                        }
                    }
                }
                .background(alignment: .leading) {
                    Rectangle().fill(Palette.mist).frame(width: 2).padding(.vertical, 24).padding(.leading, 2)
                }
            }
        }
    }

    private func timelineRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Circle().fill(Palette.green).frame(width: 6, height: 6).accessibilityHidden(true)
            content().card(radius: 15)
        }
    }

    @ViewBuilder
    private var milestone: some View {
        let streak = model.archive.consecutiveMonths(through: model.day, homeID: model.house.id)
        if streak > 0 {
            Button { model.present(.card(false)) } label: {
                HStack {
                    IconRow(title: L.f("streak", streak), icon: "rosette", chevron: false)
                    ProgressView(value: Double(min(streak, 12)), total: 12).frame(maxWidth: 66)
                        .accessibilityHidden(true)
                    Image(systemName: "chevron.right").font(.caption).padding(.trailing, 12)
                }.background(Palette.mist, in: RoundedRectangle(cornerRadius: 15))
            }.buttonStyle(.plain).accessibilityIdentifier("streak-banner")
        }
        if model.archive.reachedYear(through: model.day, homeID: model.house.id) {
            Button { model.present(.card(true)) } label: {
                IconRow(title: L.t("milestone.year"), subtitle: L.t("share.card"),
                        icon: "rosette", color: Palette.mustard).card()
            }.buttonStyle(.plain).accessibilityIdentifier("milestone-year")
        }
    }

    private func addEntry() {
        model.present(.entry(LogEntry(homeID: model.house.id)))
    }

    private func openOptions(_ task: CareTask) {
        actual = model.day.date
        showActual = false
        options = options?.id == task.id ? nil : task
    }

    private func taskOptions(_ task: CareTask) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            SectionTitle(title: task.title)
            Text(task.due.formatted + " · " + model.archive.roomName(task.roomID))
                .font(.caption).foregroundStyle(Palette.muted)
            if model.canEdit {
                TextButton(title: L.t("snooze"), id: "snooze-task") {
                    if model.snoozeTomorrow(task) { options = nil }
                }
                TextButton(title: L.t("skip"), id: "skip-task") { if model.skip(task) { options = nil } }
                TextButton(title: L.t("complete.date"), id: "complete-on-date") { showActual.toggle() }
                if showActual {
                    DatePicker(L.t("date"), selection: $actual, in: ...model.day.date, displayedComponents: .date)
                        .accessibilityIdentifier("actual-completion-date")
                    TextButton(title: L.t("complete"), id: "confirm-completion-date") {
                        if model.complete(task, on: CivilDay(actual)) { options = nil }
                    }
                }
            }
            TextButton(title: L.t("edit"), id: "edit-next-task") { options = nil; model.present(.task(task)) }
            TextButton(title: L.t("close"), id: "close-task-options") { options = nil }
        }.padding(12).card()
            .id("today-options")
    }
}

struct TasksView: View {
    @EnvironmentObject private var model: HomeModel
    var body: some View {
        ScrollView {
            VStack(spacing: 11) {
                ActionButton(title: L.t("add.task"), icon: "plus", id: "add-task") {
                    if model.canEnableTasks(1, homeID: model.house.id) {
                        model.present(.task(CareTask(homeID: model.house.id, title: "")))
                    } else { model.present(.paywall) }
                }.disabled(!model.canEdit)
                ActionButton(title: L.t("apply.template"), icon: "list.bullet.clipboard", id: "tasks-template", primary: false) {
                    model.present(.checklist(.northAmerica))
                }.disabled(!model.canEdit)
                Button { model.go(.calendar) } label: {
                    IconRow(title: L.t("care.calendar"), icon: "calendar", color: Palette.blue)
                }.buttonStyle(.plain).card().accessibilityIdentifier("tasks-calendar")
                ForEach(model.due + model.tasks.filter { !$0.enabled }) { task in
                    HStack(spacing: 0) {
                        Button { model.present(.task(task)) } label: {
                            IconRow(title: task.title,
                                    subtitle: task.enabled ? task.due.formatted + " · " + task.cycle.title : L.t("paused"),
                                    icon: "calendar", color: task.due < model.day ? Palette.brick : Palette.blue)
                        }.buttonStyle(.plain).accessibilityIdentifier("edit-task-" + task.id.uuidString)
                        if task.enabled && model.canEdit {
                            IconButton(label: L.t("complete"), icon: "checkmark", id: "task-complete-" + task.id.uuidString) {
                                model.complete(task)
                            }.padding(.trailing, 8)
                        }
                    }.card()
                }
            }.page()
        }.background(Palette.paper).homeBack()
            .navigationTitle(L.t("all.tasks")).navigationBarTitleDisplayMode(.inline)
    }
}
