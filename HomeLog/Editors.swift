import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension String {
    var cleaned: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct HouseEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State private var draft: House
    @State private var confirmingDeletion = false

    init(house: House?) { _draft = State(initialValue: house ?? House(name: "")) }

    var body: some View {
        EditorPage(title: L.t("house.edit")) {
            Form {
                TextField(L.t("name"), text: $draft.name).accessibilityIdentifier("house-name")
                TextField(L.t("address"), text: $draft.address).accessibilityIdentifier("house-address")
                TextField(L.t("owner"), text: $draft.owner).accessibilityIdentifier("house-owner")
                TextField(L.t("contact"), text: $draft.contact).accessibilityIdentifier("house-contact")
                Picker(L.t("building"), selection: $draft.building) {
                    Text(L.t("none")).tag(nil as BuildingType?).accessibilityIdentifier("building-none")
                    ForEach(BuildingType.allCases) { type in
                        Text(type.title).tag(Optional(type)).accessibilityIdentifier("building-" + type.rawValue)
                    }
                }.accessibilityIdentifier("house-building")
                ActionButton(title: L.t("save"), icon: "checkmark", id: "save-house") {
                    draft.name = draft.name.cleaned
                    model.act { try model.saveHouse(draft); model.panel = nil }
                }.disabled(draft.name.cleaned.isEmpty || !model.canEditHome(draft.id))
                if model.archive.houses.contains(where: { $0.id == draft.id }), model.isOwnedHome(draft.id) {
                    if model.state.shares?[draft.id]?.deleteRequested == true {
                        Text(L.t("share.delete.pending")).font(.footnote)
                    } else {
                        Button(L.t("share.delete.home"), role: .destructive) { confirmingDeletion = true }
                    }
                }
            }.scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
        }
        .confirmationDialog(L.t("share.delete.home"), isPresented: $confirmingDeletion, titleVisibility: .visible) {
            Button(L.t("share.delete.home"), role: .destructive) {
                model.act { try model.requestHomeDeletion(draft.id); model.panel = nil }
            }
        } message: { Text(L.t("share.delete.note")) }
    }
}

struct RoomEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State private var room: Room?
    @State private var name: String

    init(room: Room?) {
        _room = State(initialValue: room)
        _name = State(initialValue: room?.name ?? "")
    }

    var body: some View {
        EditorPage(title: L.t("room.edit")) {
            Form {
                TextField(L.t("name"), text: $name).accessibilityIdentifier("room-name")
                ActionButton(title: L.t("save"), icon: "checkmark", id: "save-room") {
                    var value = room ?? Room(homeID: model.house.id, name: "")
                    value.name = name.cleaned
                    model.act { try model.saveRoom(value); model.panel = nil }
                }.disabled(name.cleaned.isEmpty)
            }.scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
        }
    }
}

struct ItemEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State private var draft: ArchiveItem
    @State private var newMedia: [Media] = []
    @State private var showDelete = false
    @FocusState private var focus: String?

    init(item: ArchiveItem) { _draft = State(initialValue: item) }

    private var existing: Bool { model.archive.items.contains { $0.id == draft.id } }
    private var currentMedia: [Media] { (model.archive.media + newMedia).filter { draft.media.contains($0.id) } }

    var body: some View {
        EditorPage(title: draft.kind.title, cancelTitle: L.t("cancel")) {
            VStack(spacing: 0) {
                Form {
                    Section {
                        TextField(L.t("name"), text: $draft.name).focused($focus, equals: "name").submitLabel(.done)
                            .onSubmit { focus = nil }.accessibilityIdentifier("item-name")
                        RoomPicker(homeID: draft.homeID, selection: $draft.roomID, id: "item-room")
                        if draft.kind == .filter || draft.kind == .bulb {
                            DevicePicker(homeID: draft.homeID, selection: $draft.deviceID, id: "item-device")
                        }
                        if draft.kind == .paint {
                            ColorPicker(L.t("sample.color"), selection: color, supportsOpacity: false)
                                .accessibilityIdentifier("paint-color-picker")
                            NavigationLink(L.t("also.used.in")) {
                                Form {
                                    ForEach(model.archive.rooms.filter { $0.homeID == draft.homeID && $0.id != draft.roomID }) { room in
                                        Toggle(room.name, isOn: extraRoom(room.id)).accessibilityIdentifier("also-room-" + room.id.uuidString)
                                    }
                                }.navigationTitle(L.t("also.used.in")).homeBack()
                            }.accessibilityIdentifier("paint-extra-rooms")
                        }
                        if draft.kind == .paint {
                            field(.code)
                        }
                    }
                    Section(L.t("device.archive")) {
                        ForEach(draft.kind.fields.filter { draft.kind != .paint || $0 != .code }) { field($0) }
                        if draft.kind == .paint {
                            OptionalDay(title: L.t("paint.date"), value: $draft.installed, id: "paint-date")
                        } else if draft.kind == .appliance {
                            OptionalDay(title: L.t("purchase.date"), value: $draft.purchase, id: "purchase-date")
                            OptionalDay(title: L.t("installed.date"), value: $draft.installed, id: "installed-date")
                            OptionalDay(title: L.t("warranty"), value: $draft.warranty, id: "warranty-date")
                        }
                    }
                    MediaEditor(title: L.t(draft.kind == .appliance ? "nameplate" : "attachments"),
                                selected: $draft.media, added: $newMedia, media: currentMedia)
                    if existing {
                        Toggle(L.t("archived"), isOn: $draft.archived).accessibilityIdentifier("item-archived")
                        if showDelete {
                            Text(L.t("delete.item.confirm")).font(.footnote)
                            TextButton(title: L.t("delete"), id: "confirm-delete-item") {
                                model.act { try model.deleteItem(draft.id); model.panel = nil
                                    if model.tab == .today { _ = model.todayPath.popLast() }
                                    if model.tab == .archive { _ = model.archivePath.popLast() }
                                }
                            }
                        } else {
                            TextButton(title: L.t("delete"), id: "delete-item") { showDelete = true }
                        }
                    }
                }
                .scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
                ActionButton(title: L.t("save"), icon: "checkmark", id: "save-item") {
                    focus = nil
                    draft.name = draft.name.cleaned
                    let primaryRoom = draft.roomID
                    draft.extraRoomIDs?.removeAll { $0 == primaryRoom }
                    model.act { try model.saveItem(draft, newMedia: newMedia); model.panel = nil }
                }.disabled(draft.name.cleaned.isEmpty).padding(.horizontal, 20).padding(.vertical, 7)
            }
        }
    }

    private func field(_ field: ItemField) -> some View {
        TextField(field.title, text: Binding(get: { draft[field] }, set: { draft[field] = $0 }),
                  axis: field == .notes ? .vertical : .horizontal)
            .focused($focus, equals: field.rawValue).submitLabel(.done).onSubmit { focus = nil }
            .accessibilityIdentifier("field-" + field.rawValue)
    }

    private var color: Binding<Color> {
        Binding(get: { Color(rgb: draft.color) }, set: { color in
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            if UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
                let r = UInt32((red.clamped * 255).rounded())
                let g = UInt32((green.clamped * 255).rounded())
                let b = UInt32((blue.clamped * 255).rounded())
                draft.color = (r << 16) | (g << 8) | b
            }
        })
    }

    private func extraRoom(_ id: UUID) -> Binding<Bool> {
        Binding(get: { (draft.extraRoomIDs ?? []).contains(id) }, set: { on in
            var ids = draft.extraRoomIDs ?? []
            ids.removeAll { $0 == id }
            if on { ids.append(id) }
            draft.extraRoomIDs = ids
        })
    }
}

private extension CGFloat {
    var clamped: CGFloat { Swift.min(1, Swift.max(0, self)) }
}

struct OptionalDay: View {
    let title: String
    @Binding var value: CivilDay?
    let id: String

    var body: some View {
        Toggle(title, isOn: Binding(get: { value != nil }, set: { value = $0 ? CivilDay() : nil }))
            .accessibilityIdentifier(id + "-enabled")
        if value != nil {
            DatePicker(title, selection: Binding(get: { value?.date ?? Date() }, set: { value = CivilDay($0) }),
                       displayedComponents: .date).accessibilityIdentifier(id)
        }
    }
}

struct RoomPicker: View {
    @EnvironmentObject private var model: HomeModel
    let homeID: UUID
    @Binding var selection: UUID?
    let id: String

    var body: some View {
        Picker(L.t("room"), selection: $selection) {
            Text(L.t("no.room")).tag(nil as UUID?).accessibilityIdentifier(id + "-none")
            ForEach(model.archive.rooms.filter { $0.homeID == homeID }) { room in
                Text(room.name).tag(Optional(room.id)).accessibilityIdentifier(id + "-" + room.id.uuidString)
            }
        }.accessibilityIdentifier(id)
    }
}

struct DevicePicker: View {
    @EnvironmentObject private var model: HomeModel
    let homeID: UUID
    @Binding var selection: UUID?
    let id: String

    var body: some View {
        Picker(L.t("linked.device"), selection: $selection) {
            Text(L.t("none")).tag(nil as UUID?).accessibilityIdentifier(id + "-none")
            ForEach(model.archive.items.filter { $0.homeID == homeID && $0.kind == .appliance && (!$0.archived || $0.id == selection) }) { item in
                Text(item.name).tag(Optional(item.id)).accessibilityIdentifier(id + "-" + item.id.uuidString)
            }
        }.accessibilityIdentifier(id)
    }
}

struct EntryEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State private var entry: LogEntry
    @State private var amount: String
    @State private var newMedia: [Media] = []
    @State private var showDelete = false
    @FocusState private var focus: String?
    private let budget: RenovationBudgetItem?

    init(entry: LogEntry, budget: RenovationBudgetItem? = nil) {
        _entry = State(initialValue: entry)
        _amount = State(initialValue: entry.amount?.formatted(.number.grouping(.never)) ?? "")
        self.budget = budget
    }

    private var existing: Bool { model.archive.log.contains { $0.id == entry.id } }
    private var editing: Bool { model.canEditHome(entry.homeID) }

    var body: some View {
        EditorPage(title: editing ? L.t(existing ? "entry.edit" : "add.entry") : entry.title,
                   cancelTitle: L.t(editing ? "cancel" : "close")) {
            if editing { fields }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        IconRow(title: L.t("share.readOnly"), icon: "lock", chevron: false).card()
                        IconRow(title: entry.kind.title, subtitle: entry.day.formatted,
                                icon: entry.kind.icon, chevron: false).card()
                        if let amount = entry.amount { Text(L.money(amount, currency: entry.currency)) }
                        if let room = entry.roomID { Text(model.archive.roomName(room)) }
                        if !entry.vendor.isEmpty { Text(entry.vendor) }
                        if let contact = entry.vendorContact { Text(contact) }
                        if !entry.notes.isEmpty { Text(entry.notes) }
                        ForEach(model.archive.media.filter { entry.media.contains($0.id) }) { file in
                            MediaPreviewLink(media: file)
                        }
                    }.page()
                }
            }
        }
    }

    private var fields: some View {
        VStack(spacing: 0) {
            Form {
                TextField(L.t("entry.prompt"), text: $entry.title).focused($focus, equals: "title").submitLabel(.done)
                    .onSubmit { focus = nil }.accessibilityIdentifier("entry-title")
                Picker(L.t("type"), selection: $entry.kind) {
                    ForEach(RecordKind.allCases) { kind in
                        Text(kind.title).tag(kind).accessibilityIdentifier("entry-type-" + kind.rawValue)
                    }
                }.accessibilityIdentifier("entry-type")
                DatePicker(L.t("date"), selection: Binding(get: { entry.day.date }, set: { entry.day = CivilDay($0) }),
                           in: ...model.day.date, displayedComponents: .date).accessibilityIdentifier("entry-date")
                RoomPicker(homeID: entry.homeID, selection: $entry.roomID, id: "entry-room")
                DevicePicker(homeID: entry.homeID, selection: $entry.deviceID, id: "entry-device")
                Section(L.t("details")) {
                    TextField(L.t("vendor"), text: $entry.vendor).accessibilityIdentifier("entry-vendor")
                    if !entry.vendor.trimmingCharacters(in: .whitespaces).isEmpty {
                        TextField(L.t("vendor.contact"), text: Binding(get: { entry.vendorContact ?? "" },
                                                                      set: { entry.vendorContact = $0.isEmpty ? nil : $0 }))
                            .keyboardType(.emailAddress).textInputAutocapitalization(.never)
                            .accessibilityIdentifier("entry-vendor-contact")
                    }
                    TextField(L.t("amount"), text: $amount).keyboardType(.decimalPad)
                        .focused($focus, equals: "amount").accessibilityIdentifier("entry-amount")
                    TextField(L.t("currency"), text: $entry.currency).textInputAutocapitalization(.characters)
                        .disabled(budget != nil || model.archive.project(for: entry.id) != nil)
                        .accessibilityIdentifier("entry-currency")
                    TextField(L.t("field.notes"), text: $entry.notes, axis: .vertical).accessibilityIdentifier("entry-notes")
                }
                MediaEditor(title: L.t("receipt"), selected: $entry.media, added: $newMedia,
                            media: (model.archive.media + newMedia).filter { entry.media.contains($0.id) })
                if existing && !entry.media.isEmpty {
                    TextButton(title: L.t("feature.attachments"), id: "export-entry-attachments") {
                        model.feature(.attachments, panel: .attachments(entry.id, true))
                    }
                }
                if existing && entry.taskID == nil && budget == nil {
                    TextButton(title: L.t("delete"), id: "delete-entry") { showDelete = true }
                    if showDelete {
                        TextButton(title: L.t("delete.confirm"), id: "confirm-delete-entry") {
                            model.act {
                                try model.mutate {
                                    $0.detachExpense(entry.id)
                                    $0.log.removeAll { $0.id == entry.id }
                                }
                                model.panel = nil
                            }
                        }
                    }
                }
            }.scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
                .task {
                    guard !existing else { return }
                    try? await Task.sleep(for: .milliseconds(320))
                    if !Task.isCancelled { focus = "title" }
                }
            ActionButton(title: L.t("save"), icon: "checkmark", id: "save-entry", action: save)
                .disabled(entry.title.cleaned.isEmpty).padding(.horizontal, 20).padding(.vertical, 7)
        }
    }

    private func save() {
        focus = nil
        entry.title = entry.title.cleaned
        entry.currency = entry.currency.cleaned.uppercased()
        if amount.cleaned.isEmpty && (budget != nil || model.archive.project(for: entry.id) != nil) {
            model.notice = L.t("invalid.amount")
            return
        } else if amount.cleaned.isEmpty {
            entry.amount = nil
        } else {
            let separator = NSRegularExpression.escapedPattern(for: Locale.current.decimalSeparator ?? ".")
            let pattern = "^[0-9]+(?:\(separator)[0-9]+)?$"
            guard amount.cleaned.range(of: pattern, options: .regularExpression) != nil,
                  let value = Decimal(string: amount.cleaned, locale: .current), value >= 0,
                  value <= 999_999_999_999, Locale.isoCurrencyCodes.contains(entry.currency) else {
                model.notice = L.t("invalid.amount")
                return
            }
            entry.amount = value
        }
        model.act { try model.record(entry, newMedia: newMedia, budget: budget); model.panel = nil }
    }
}

struct TaskEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State private var task: CareTask
    @State private var lead = ""
    @State private var confirmDelete = false
    @State private var completionDay = Date()
    @State private var showCompletion = false

    init(task: CareTask) {
        _task = State(initialValue: task)
        _lead = State(initialValue: task.leadDays.map(String.init).joined(separator: ", "))
    }

    var body: some View {
        EditorPage(title: L.t("task.edit"), cancelTitle: L.t("cancel")) {
            Form {
                if !model.canEditHome(task.homeID) { Label(L.t("share.readOnly"), systemImage: "lock") }
                Section {
                    TextField(L.t("name"), text: $task.title).accessibilityIdentifier("task-title")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(TaskArt.all, id: \.self) { name in
                                let on = TaskArt.asset(for: task.title, art: task.art) == name
                                Button { task.art = name } label: {
                                    Image(name).resizable().scaledToFit().padding(5)
                                        .frame(width: 54, height: 54)
                                        .background(Color(rgb: 0xFFF6E3), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 2.5) }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(name)
                                .accessibilityIdentifier("task-art-" + name)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    RoomPicker(homeID: task.homeID, selection: $task.roomID, id: "task-room")
                    DevicePicker(homeID: task.homeID, selection: $task.deviceID, id: "task-device")
                    CycleFields(cycle: $task.cycle, id: "task-cycle")
                    DatePicker(L.t("next.due"), selection: Binding(get: { task.due.date }, set: { task.due = CivilDay($0) }),
                               displayedComponents: .date).accessibilityIdentifier("task-date")
                    if let last = task.lastDone { LabeledContent(L.t("last.done"), value: last.formatted) }
                    if let skipped = task.lastSkipped { LabeledContent(L.t("last.skipped"), value: skipped.formatted) }
                    Toggle(L.t("enabled"), isOn: $task.enabled).accessibilityIdentifier("task-enabled")
                }.disabled(!model.canEditHome(task.homeID))
                Toggle(L.t("reminders"), isOn: $task.reminders).accessibilityIdentifier("task-reminders")
                if task.reminders {
                    TextField(L.t("lead.days"), text: $lead).accessibilityIdentifier("lead-days")
                    if !model.entitlement.hasPro {
                        Text(L.t("lead.free")).font(.caption).foregroundStyle(Palette.muted)
                    }
                    if !model.state.notifications {
                        TextButton(title: L.t("notifications.enable"), id: "task-enable-notifications") {
                            Task { await model.setNotifications(true) }
                        }.disabled(model.permissionInProgress)
                    }
                }
                ActionButton(title: L.t("save"), icon: "checkmark", id: "save-task", action: save)
                    .disabled(task.title.cleaned.isEmpty || !task.cycle.valid)
                if model.canEditHome(task.homeID), let existing = model.tasks.first(where: { $0.id == task.id }) {
                    if existing.enabled {
                        taskActions(existing)
                    }
                    TextButton(title: L.t("delete"), id: "delete-task") { confirmDelete = true }
                    if confirmDelete {
                        TextButton(title: L.t("delete.confirm"), id: "confirm-delete-task") {
                            model.act { try model.mutate { data in data.tasks.removeAll { $0.id == task.id } }; model.panel = nil }
                        }
                    }
                }
            }.scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
        }
    }

    private func taskActions(_ existing: CareTask) -> some View {
        Section(L.t("task.options")) {
            TextButton(title: L.t("complete.date"), id: "task-open-completion") {
                completionDay = model.day.date
                showCompletion.toggle()
            }
            if showCompletion {
                DatePicker(L.t("date"), selection: $completionDay, in: ...model.day.date, displayedComponents: .date)
                    .accessibilityIdentifier("task-completion-day")
                TextButton(title: L.t("complete"), id: "task-confirm-completion") {
                    if model.complete(existing, on: CivilDay(completionDay)) { model.panel = nil }
                }
            }
            TextButton(title: L.t("snooze"), id: "task-snooze") {
                if model.snoozeTomorrow(existing) { model.panel = nil }
            }
            TextButton(title: L.t("skip"), id: "task-skip") {
                if model.skip(existing) { model.panel = nil }
            }
        }
    }

    private func save() {
        let fields = lead.split(separator: ",", omittingEmptySubsequences: true)
        let values = fields.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard fields.count == values.count, values.count <= 8, values.allSatisfy({ (1...365).contains($0) }) else {
            model.notice = L.t("invalid.lead")
            return
        }
        task.leadDays = Set(values).sorted()
        if !model.canEditHome(task.homeID) {
            if !task.reminders { task.snoozeUntil = nil }
            model.act { try model.saveTask(task); model.panel = nil }
            return
        }
        if task.cycle.unit == .season, !task.cycle.months.contains(task.due.month) || task.due.day != 1 {
            task.due = task.cycle.next(after: task.due.adding(.day, -1))
        }
        if !task.enabled || !task.reminders || task.due != model.tasks.first(where: { $0.id == task.id })?.due {
            task.snoozeUntil = nil
        }
        task.title = task.title.cleaned
        model.act { try model.saveTask(task); model.panel = nil }
    }
}

struct CycleFields: View {
    @Binding var cycle: Cycle
    let id: String

    var body: some View {
        Picker(L.t("cycle"), selection: Binding(get: { cycle.unit }, set: {
            cycle.unit = $0
            cycle.months = $0 == .season ? [CivilDay().month] : []
            if $0 == .season { cycle.count = 1 }
        })) {
            ForEach(CycleUnit.allCases) { unit in
                Text(unit.title).tag(unit).accessibilityIdentifier(id + "-" + unit.rawValue)
            }
        }.accessibilityIdentifier(id)
        if cycle.unit == .season {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 58))]) {
                ForEach(1...12, id: \.self) { month in
                    Button {
                        if cycle.months.contains(month) { cycle.months.removeAll { $0 == month } }
                        else { cycle.months.append(month); cycle.months.sort() }
                    } label: {
                        Text(Calendar(identifier: .gregorian).shortMonthSymbols[month - 1])
                            .frame(minWidth: 44, minHeight: 44)
                            .background(cycle.months.contains(month) ? Palette.mist : Palette.paper, in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(.plain).accessibilityIdentifier(id + "-month-" + String(month))
                        .accessibilityAddTraits(cycle.months.contains(month) ? .isSelected : [])
                }
            }
        } else {
            Stepper(value: $cycle.count, in: 1...365) {
                Text(cycle.title)
            }.accessibilityIdentifier(id + "-interval")
        }
    }
}

struct MediaEditor: View {
    @EnvironmentObject private var model: HomeModel
    let title: String
    @Binding var selected: [UUID]
    @Binding var added: [Media]
    let media: [Media]
    @State private var picker: PhotosPickerItem?
    @State private var chooseFile = false
    @State private var loading = false

    var body: some View {
        Section(title) {
            ForEach(media) { item in
                HStack {
                    MediaPreviewLink(media: item)
                    IconButton(label: L.t("remove.attachment"), icon: "xmark", id: "remove-media-" + item.id.uuidString) {
                        selected.removeAll { $0 == item.id }
                        added.removeAll { $0.id == item.id }
                    }
                }
            }
            if selected.isEmpty || model.entitlement.hasPro {
                PhotosPicker(selection: $picker, matching: .images) {
                    Label(L.t("add.photo"), systemImage: "photo").frame(minHeight: 44)
                }.accessibilityIdentifier("add-photo").disabled(loading)
            } else {
                TextButton(title: L.t("add.photo"), id: "add-photo") { model.present(.paywall) }
            }
            TextButton(title: L.t("attach.file"), id: "attach-file") {
                if model.entitlement.hasPro { chooseFile = true } else { model.present(.paywall) }
            }.disabled(loading)
        }
        .onChange(of: picker) { _, value in
            guard let value else { return }
            loading = true
            Task {
                defer { picker = nil; loading = false }
                do {
                    guard let bytes = try await value.loadTransferable(type: Data.self), let image = UIImage(data: bytes) else {
                        throw HomeError.invalid
                    }
                    let scale = min(1, 1800 / max(image.size.width, image.size.height))
                    let size = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    let renderer = UIGraphicsImageRenderer(size: size, format: format)
                    let jpg = renderer.jpegData(withCompressionQuality: 0.86) { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
                    try append(Media(name: L.t("photo") + ".jpg", bytes: jpg))
                } catch { model.show(error) }
            }
        }
        .fileImporter(isPresented: $chooseFile, allowedContentTypes: [.pdf, .image, .plainText]) { result in
            model.act {
                let url = try result.get()
                try append(Media(name: url.lastPathComponent, bytes: try FileAccess.read(url, limit: Backup.mediaLimit)))
            }
        }
    }

    private func append(_ item: Media) throws {
        guard !item.bytes.isEmpty, item.bytes.count <= Backup.mediaLimit else { throw HomeError.tooLarge }
        added.append(item)
        selected.append(item.id)
    }
}
