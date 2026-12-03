import SwiftUI

struct LogView: View {
    @EnvironmentObject private var model: HomeModel
    var deviceID: UUID? = nil
    @State private var filter: RecordKind?
    @State private var showFilters = false
    @State private var house: UUID?
    @State private var room: UUID?
    @State private var useDates = false
    @State private var start = CivilDay().adding(.month, -1).date
    @State private var end = CivilDay().date
    @State private var showPros = false
    @State private var vendor: String?

    private var results: [LogEntry] {
        model.archive.log.filter { entry in
            (deviceID == nil || entry.deviceID == deviceID) &&
            (house == nil || entry.homeID == house) &&
            (room == nil || entry.roomID == room) &&
            (filter == nil || filter == entry.kind) &&
            (vendor == nil || entry.vendor.trimmingCharacters(in: .whitespaces) == vendor) &&
            (!useDates || (entry.day >= CivilDay(min(start, end)) && entry.day <= CivilDay(max(start, end))))
        }.sorted { ($0.day, $0.id.uuidString) > ($1.day, $1.id.uuidString) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if deviceID == nil {
                    HStack {
                        Text(L.t("log")).font(.largeTitle.bold()).foregroundStyle(Palette.ink)
                        Spacer()
                        IconButton(label: L.t("settings"), icon: "gearshape", id: "log-settings") { model.present(.settings) }
                        IconButton(label: L.t("add.entry"), icon: "plus", id: "log-add") {
                            model.present(.entry(LogEntry(homeID: house ?? model.house.id)))
                        }.disabled(!model.canEditHome(house ?? model.house.id))
                    }
                }
                kindFilter
                HStack {
                    TextButton(title: L.t("filters"), id: "log-filters") { showFilters.toggle() }
                    if deviceID == nil && !pros.isEmpty {
                        TextButton(title: L.t("pros.title"), id: "log-pros") { showPros.toggle() }
                    }
                    Spacer()
                    Text(L.f("entries.count", results.count)).font(.caption).foregroundStyle(Palette.muted)
                }
                if showFilters { advancedFilters }
                if showPros { prosCard }
                if deviceID == nil {
                    NavigationLink {
                        ContractorView()
                    } label: {
                        IconRow(title: L.t("contractor.title"), icon: "person.crop.rectangle", color: Palette.clay)
                    }.buttonStyle(.plain).card().accessibilityIdentifier("log-contractor-quotes")
                }
                if let vendor {
                    HStack {
                        Label(vendor, systemImage: "person.crop.circle").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.forest)
                        Spacer()
                        TextButton(title: L.t("all"), id: "log-pro-clear") { self.vendor = nil }
                    }
                }
                if results.isEmpty { EmptyIllustration(title: L.t("log.empty"), image: "emptyLogNotebook") }
                ForEach(results) { entry in EntryRow(entry: entry) }
            }.page()
        }
        .background(Palette.paper)
        .toolbar(deviceID == nil ? .hidden : .visible, for: .navigationBar)
        .navigationTitle(L.t("repair.history"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let requested = model.logFilter { filter = requested; model.logFilter = nil }
        }
    }

    struct Pro: Identifiable {
        var id: String { name }
        let name: String
        let contact: String?
        let jobs: Int
        let last: CivilDay
        let totals: [String: Decimal]
    }

    private var pros: [Pro] {
        let grouped = Dictionary(grouping: model.archive.log.filter { !$0.vendor.trimmingCharacters(in: .whitespaces).isEmpty }) {
            $0.vendor.trimmingCharacters(in: .whitespaces)
        }
        return grouped.map { name, entries in
            let sorted = entries.sorted { $0.day > $1.day }
            var totals: [String: Decimal] = [:]
            for entry in entries { if let amount = entry.amount { totals[entry.currency, default: 0] += amount } }
            return Pro(name: name, contact: sorted.compactMap(\.vendorContact).first { !$0.isEmpty },
                       jobs: entries.count, last: sorted[0].day, totals: totals)
        }.sorted { ($0.last, $0.name) > ($1.last, $1.name) }
    }

    private var prosCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(pros) { pro in
                HStack(spacing: 6) {
                    Button { vendor = pro.name; showPros = false } label: {
                        IconRow(title: pro.name, subtitle: proSubtitle(pro), icon: "person.crop.circle", chevron: false)
                    }.buttonStyle(.plain).accessibilityIdentifier("pro-" + pro.name)
                    if let contact = pro.contact, let url = Self.contactURL(contact) {
                        Link(destination: url) {
                            Image(systemName: contact.contains("@") ? "envelope.fill" : "phone.fill")
                                .frame(width: 44, height: 44).foregroundStyle(Palette.green)
                        }.accessibilityLabel(contact).accessibilityIdentifier("pro-contact-" + pro.name)
                    }
                }
            }
        }.padding(8).card()
    }

    private func proSubtitle(_ pro: Pro) -> String {
        var parts = [L.f("pros.jobs", pro.jobs), pro.last.formatted]
        parts += pro.totals.sorted { $0.key < $1.key }.map { $0.value.formatted(.currency(code: $0.key)) }
        return parts.joined(separator: " · ")
    }

    static func contactURL(_ contact: String) -> URL? {
        let text = contact.trimmingCharacters(in: .whitespaces)
        if text.contains("@") { return URL(string: "mailto:" + text) }
        let digits = text.filter { $0.isNumber || $0 == "+" }
        return digits.count >= 3 ? URL(string: "tel:" + digits) : nil
    }

    private var kindFilter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                chip(nil)
                ForEach(RecordKind.allCases) { chip($0) }
            }
        }
    }

    private func chip(_ kind: RecordKind?) -> some View {
        Button { filter = kind } label: {
            Text(kind?.title ?? L.t("all"))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).frame(minHeight: 44)
                .foregroundStyle(filter == kind ? .white : Palette.forest)
                .background(filter == kind ? Palette.green : .white, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("filter-" + (kind?.rawValue ?? "all"))
        .accessibilityAddTraits(filter == kind ? .isSelected : [])
    }

    private var advancedFilters: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L.t("houses"), selection: $house) {
                Text(L.t("all.houses")).tag(nil as UUID?).accessibilityIdentifier("log-house-all")
                ForEach(model.archive.houses) { item in
                    Text(item.name).tag(Optional(item.id)).accessibilityIdentifier("filter-house-" + item.id.uuidString)
                }
            }.accessibilityIdentifier("log-house").onChange(of: house) { _, _ in room = nil }
            Picker(L.t("room"), selection: $room) {
                Text(L.t("all.rooms")).tag(nil as UUID?).accessibilityIdentifier("log-room-all")
                ForEach(model.archive.rooms.filter { house == nil || $0.homeID == house }) { item in
                    Text(item.name).tag(Optional(item.id)).accessibilityIdentifier("filter-room-" + item.id.uuidString)
                }
            }.accessibilityIdentifier("log-room")
            Toggle(L.t("date.range"), isOn: $useDates).accessibilityIdentifier("log-use-dates")
            if useDates {
                DatePicker(L.t("start.date"), selection: $start, displayedComponents: .date).accessibilityIdentifier("log-start")
                DatePicker(L.t("end.date"), selection: $end, displayedComponents: .date).accessibilityIdentifier("log-end")
            }
        }.padding(11).card()
    }
}

struct EntryRow: View {
    @EnvironmentObject private var model: HomeModel
    let entry: LogEntry

    var body: some View {
        VStack(spacing: 0) {
            Button { model.present(.entry(entry)) } label: {
                HStack(spacing: 0) {
                    IconRow(title: entry.title, subtitle: entry.day.formatted + " · " + entry.kind.title,
                            icon: entry.kind.icon, color: Palette.forRecord(entry.kind), chevron: false)
                    if let amount = entry.amount {
                        Text(amount.formatted(.currency(code: entry.currency)))
                            .font(.caption.weight(.semibold)).foregroundStyle(Palette.forest)
                            .padding(.trailing, 12)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("entry-" + entry.kind.rawValue + "-" + entry.id.uuidString)
            if let project = model.archive.project(for: entry.id) {
                Divider().padding(.horizontal, 12)
                Button { model.openProject(project.id) } label: {
                    IconRow(title: project.name, subtitle: L.t("project.link"),
                            icon: "hammer", color: Palette.clay)
                }.buttonStyle(.plain).accessibilityIdentifier("entry-project-" + entry.id.uuidString)
            }
        }.card()
    }
}
