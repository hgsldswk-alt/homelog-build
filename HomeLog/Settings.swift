import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var model: HomeModel
    @EnvironmentObject private var purchases: Purchases
    @State private var export = false
    @State private var importFile = false
    @State private var document = BackupDocument()
    @State private var pending: (archive: Archive, selectedHome: UUID?)?

    var body: some View {
        EditorPage(title: L.t("settings")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !Launch.freePeriod {
                        ActionButton(title: L.t(purchases.entitlement.hasPro ? "premium.active" : "upgrade"),
                                     icon: "key", id: "settings-upgrade") { model.present(.paywall) }
                            .disabled(purchases.entitlement.hasPro)
                    }
                    houses
                    Button { model.present(.sharing) } label: {
                        IconRow(title: L.t("share.family"), subtitle: sharingStatus, icon: "person.2", color: Palette.blue)
                    }.buttonStyle(.plain).card().accessibilityIdentifier("settings-family-sharing")
                    row("nearby.title", "iphone.gen3.radiowaves.left.and.right", "settings-nearby-sync") { model.present(.nearby) }
                    notifications
                    SectionTitle(title: L.t("checklist"))
                    row("apply.template", "list.bullet.clipboard", "settings-templates") { model.present(.checklist(.northAmerica)) }
                        .disabled(!model.canEdit)
                    row("checklist.transfer", "number", "settings-checklist") { model.present(.checklist(nil)) }
                    SectionTitle(title: L.t("backup"))
                    row("backup.export", "externaldrive", "backup-export") { prepareBackup() }
                    row("backup.import", "arrow.down.doc", "backup-import") { importFile = true }
                    if let pending { restorePreview(pending) }
                    SectionTitle(title: L.t("share.export"))
                    row("share.card", "square.and.arrow.up", "settings-share-card") { model.present(.card(false)) }
                    row("feature.spending", "chart.bar.xaxis", "settings-spending") { model.feature(.spending, panel: .spending) }
                    row("restore.purchases", "arrow.clockwise", "settings-restore-purchases") {
                        Task { await purchases.restore() }
                    }.disabled(purchases.busy)
                    if let message = purchases.message { Text(message).font(.footnote).foregroundStyle(Palette.muted) }
                    row("settings.privacy", "hand.raised", "settings-privacy") { UIApplication.shared.open(Self.privacyURL) }
                    row("settings.feedback", "envelope", "settings-feedback") { UIApplication.shared.open(Self.feedbackURL) }
                    Text("2522855586@qq.com").font(.caption).foregroundStyle(Palette.muted)
                }.page()
            }
        }
        .fileExporter(isPresented: $export, document: document, contentType: .homeBackup, defaultFilename: "HomeLog-backup") { result in
            if case .failure(let failure) = result { model.show(failure) }
        }
        .fileImporter(isPresented: $importFile, allowedContentTypes: [.homeBackup, .json]) { result in
            model.act {
                let file = try result.get()
                pending = try Backup.decodeWithSelection(FileAccess.read(file, limit: Backup.maxBytes))
            }
        }
    }

    private var houses: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionTitle(title: L.t("houses"))
            ForEach(model.archive.houses) { house in
                HStack(spacing: 0) {
                    Button {
                        self.model.act {
                            try self.model.select(house.id)
                            self.model.panel = nil
                        }
                    } label: {
                        let role = model.state.shares?[house.id]?.role
                        let status = house.id == model.house.id ? " · " + L.t("selected") : ""
                        IconRow(title: house.name,
                                subtitle: (role == .editor || role == .viewer ? L.t("share.received") : L.t("share.ownHome"))
                                    + status,
                                icon: role == .editor || role == .viewer ? "person.2" : "house", chevron: false)
                    }.buttonStyle(.plain).accessibilityIdentifier("select-house-" + house.id.uuidString)
                    if model.isOwnedHome(house.id) {
                        IconButton(label: L.t("edit"), icon: "pencil", id: "edit-house-" + house.id.uuidString) {
                            model.present(.house(house))
                        }.padding(.trailing, 8)
                    }
                }.card()
            }
            row("add.house", "plus", "add-house", action: model.newHouse)
        }
    }

    private var notifications: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(L.t("notifications"), isOn: Binding(get: { model.state.notifications }, set: { enabled in
                Task { await model.setNotifications(enabled) }
            }))
            .accessibilityIdentifier("notifications-toggle")
            .disabled(model.permissionInProgress)
            if !model.state.notifications {
                Text(L.t("notifications.note")).font(.caption).foregroundStyle(Palette.muted)
                TextButton(title: L.t("system.settings"), id: "system-settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
        }.padding(12).card()
    }

    private var sharingStatus: String {
        if model.hasPendingInvitations { return L.t("share.accepting") }
        if !model.cloudConflicts.isEmpty { return L.t("share.conflict") }
        if model.cloudIssueHomes.contains(model.house.id) { return L.t("share.failed") }
        if model.share?.pending.isEmpty == false { return L.t("share.pending") }
        return ""
    }

    static let privacyURL = URL(string: "https://hgsldswk-alt.github.io/homelog-support/#privacy")!

    static var feedbackURL: URL {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return URL(string: "mailto:2522855586@qq.com?subject=Home%20Maintenance%20Log%20" + version + "%20Feedback")!
    }

    private func row(_ key: String, _ icon: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { IconRow(title: L.t(key), icon: icon) }
            .buttonStyle(.plain).card().accessibilityIdentifier(id)
    }

    private func prepareBackup() {
        model.act {
            document = BackupDocument(data: try Backup.encode(model.archive, selectedHome: model.house.id))
            export = true
        }
    }

    private func restorePreview(_ backup: (archive: Archive, selectedHome: UUID?)) -> some View {
        let value = backup.archive
        return VStack(alignment: .leading, spacing: 7) {
            SectionTitle(title: L.t("backup.preview"))
            Text(L.f("backup.counts", value.houses.count, value.items.count, value.log.count, value.media.count))
            Text(L.t("backup.localCopy")).font(.caption).foregroundStyle(Palette.muted)
            ActionButton(title: L.t("backup.restore"), icon: "arrow.counterclockwise", id: "restore-backup") {
                model.act {
                    try model.restore(value, selectedHome: backup.selectedHome)
                    pending = nil
                    model.notice = L.t("restored")
                }
            }
            TextButton(title: L.t("cancel"), id: "cancel-backup") { pending = nil }
        }.padding(12).card()
    }
}

struct ChecklistView: View {
    @EnvironmentObject private var model: HomeModel
    @State private var region: TemplateRegion?
    @State private var tasks: [TaskTemplate]
    @State private var selected: Set<UUID>
    @State private var draftCode = ""
    @State private var outcome = ""
    @State private var editing: UUID?
    @State private var start = CivilDay().adding(.day, 1).date
    @State private var exportSelection: Set<UUID> = []
    @State private var building: BuildingType?
    @FocusState private var inputFocused: Bool

    init(initial: TemplateRegion?) {
        let values = initial?.tasks ?? []
        _region = State(initialValue: initial)
        _tasks = State(initialValue: values)
        _selected = State(initialValue: Set(values.map(\.id)))
    }

    var body: some View {
        EditorPage(title: L.t("checklist")) {
            Form {
                Section(L.t("apply.template")) {
                    Picker(L.t("building"), selection: $building) {
                        Text(L.t("none")).tag(nil as BuildingType?).accessibilityIdentifier("template-building-none")
                        ForEach(BuildingType.allCases) { type in
                            Text(type.title).tag(Optional(type)).accessibilityIdentifier("template-building-" + type.rawValue)
                        }
                    }.accessibilityIdentifier("template-building")
                        .onChange(of: building) { _, _ in
                            if let region { preview(suggestions(region)) }
                        }
                    ForEach(TemplateRegion.allCases) { region in
                        TextButton(title: region.title, id: "template-" + region.rawValue) {
                            self.region = region
                            preview(suggestions(region))
                        }
                    }
                }
                Section(L.t("checklist.import")) {
                    TextField(L.t("code.field"), text: $draftCode).focused($inputFocused)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                        .onSubmit { inputFocused = false }.accessibilityIdentifier("checklist-code")
                    TextButton(title: L.t("paste.code"), id: "paste-code") {
                        if let code = UIPasteboard.general.string { draftCode = code; decode() }
                    }
                    TextButton(title: L.t("preview.code"), id: "preview-code", action: decode).disabled(draftCode.isEmpty)
                }
                if !tasks.isEmpty { previewSection }
                if !outcome.isEmpty { Text(outcome).accessibilityIdentifier("checklist-outcome") }
                if !model.tasks.isEmpty { sharing }
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .onAppear { building = model.house.building }
        }
    }

    private var previewSection: some View {
        Section(L.t("checklist.preview")) {
            ForEach(tasks) { item in
                let bound = Binding(get: { tasks.first { $0.id == item.id } ?? item },
                                    set: { value in if let i = tasks.firstIndex(where: { $0.id == item.id }) { tasks[i] = value } })
                let task = bound.wrappedValue
                Toggle(task.title, isOn: Binding(get: { selected.contains(task.id) }, set: { enabled in
                    if enabled { selected.insert(task.id) } else { selected.remove(task.id) }
                })).accessibilityIdentifier("include-template-" + task.id.uuidString)
                Text([task.cycle.title, task.note].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Palette.muted)
                TextButton(title: L.t("edit"), id: "edit-template-" + task.id.uuidString) {
                    editing = editing == task.id ? nil : task.id
                }
                if editing == task.id {
                    TextField(L.t("name"), text: bound.title).accessibilityIdentifier("template-title")
                    CycleFields(cycle: bound.cycle, id: "template-cycle")
                }
            }
            DatePicker(L.t("start.date"), selection: $start, displayedComponents: .date).accessibilityIdentifier("checklist-start")
            ActionButton(title: L.t("checklist.add"), icon: "checkmark", id: "import-checklist") {
                inputFocused = false
                model.act {
                    let chosen = tasks.filter { selected.contains($0.id) }
                    let count = try model.importTasks(chosen, start: CivilDay(start))
                    outcome = L.f("checklist.imported", count, chosen.count - count)
                    model.notice = outcome
                    DispatchQueue.main.async {
                        editing = nil
                        selected = []
                        tasks = []
                    }
                }
            }.disabled(selected.isEmpty)
        }
    }

    private var sharing: some View {
        Section(L.t("checklist.share")) {
            ForEach(model.tasks) { task in
                Toggle(task.title, isOn: Binding(get: { exportSelection.contains(task.id) }, set: { enabled in
                    if enabled { exportSelection.insert(task.id) } else { exportSelection.remove(task.id) }
                })).accessibilityIdentifier("share-task-" + task.id.uuidString)
            }
            TextButton(title: L.t("copy.code"), id: "copy-checklist-code") {
                model.act {
                    let export = model.tasks.filter { exportSelection.contains($0.id) }
                        .map { TaskTemplate(title: $0.title, cycle: $0.cycle) }
                    UIPasteboard.general.string = try ChecklistCode.encode(export)
                    model.notice = L.t("copied")
                }
            }.disabled(exportSelection.isEmpty || exportSelection.count > ChecklistCode.maxTasks)
        }
    }

    private func decode() {
        inputFocused = false
        model.act { region = nil; preview(try ChecklistCode.decode(draftCode)) }
    }

    private func preview(_ value: [TaskTemplate]) {
        model.notice = nil
        outcome = ""
        tasks = value
        selected = Set(value.map(\.id))
        editing = nil
    }

    private func suggestions(_ region: TemplateRegion) -> [TaskTemplate] {
        region.tasks.filter { building != .apartment || $0.title != L.t("template.gutters") }
    }
}
