import SwiftUI

struct ExportView: View {
    @EnvironmentObject private var model: HomeModel
    let feature: PremiumFeature
    var subject: UUID? = nil
    var isRecord = false
    var renovation: UUID? = nil

    @State private var output: [URL] = []
    @State private var pdfBytes: Data?
    @State private var options = PDFOptions()
    @State private var renderedOptions: PDFOptions?
    @State private var showOptions = false
    @State private var year = CivilDay().year
    @State private var house: UUID?
    @State private var kind: RecordKind?
    @State private var byDate = false
    @State private var start = CivilDay().adding(.year, -1).date
    @State private var end = CivilDay().date
    @State private var reportRows: [SpendingRow] = []
    @State private var generated = false
    @State private var groupByProject = false
    @State private var renderedProjectGrouping = false

    var body: some View {
        EditorPage(title: feature.title) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !generated && model.access(feature) == .sample {
                        IconRow(title: L.t("sample.notice"), icon: "ticket", color: Palette.mustard, chevron: false)
                            .card().accessibilityIdentifier("sample-notice")
                    }
                    switch feature {
                    case .pdf: pdfContent
                    case .spending: spendingContent
                    case .attachments: attachmentContent
                    }
                    if !output.isEmpty && (feature != .pdf || renderedOptions == currentPDFOptions)
                        && (feature != .spending || renderedProjectGrouping == groupByProject) {
                        ShareLink(items: output) {
                            Label(L.t("share.files"), systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 52)
                                .foregroundStyle(.white).background(Palette.green, in: RoundedRectangle(cornerRadius: 14))
                        }.accessibilityIdentifier("share-export")
                    }
                }.page()
            }
        }
    }

    private var pdfContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let pdfBytes {
                PDFPreview(data: pdfBytes).frame(height: 440).clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityElement(children: .contain).accessibilityIdentifier("pdf-preview")
            }
            TextButton(title: L.t("pdf.options"), id: "pdf-options") { showOptions.toggle() }
            if showOptions { pdfOptions }
            if !generated || showOptions || renderedOptions != currentPDFOptions {
                ActionButton(title: L.t(generated ? "update.preview" : "generate.pdf"),
                             icon: "doc.text", id: "generate-pdf", action: makePDF)
            }
        }
        .task {
            if !generated && model.access(.pdf) == .unlocked { makePDF() }
        }
    }

    private var currentPDFOptions: PDFOptions {
        var value = options
        value.projectID = renovation
        value.projects = options.projects && model.entitlement.hasPro
        value.start = byDate ? CivilDay(min(start, end)) : nil
        value.end = byDate ? CivilDay(max(start, end)) : nil
        return value
    }

    private var pdfOptions: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker(L.t("paper"), selection: $options.paper) {
                ForEach(PaperSize.allCases) { value in Text(value.title).tag(value).accessibilityIdentifier("paper-" + value.rawValue) }
            }.accessibilityIdentifier("pdf-paper")
            if renovation == nil {
                Picker(L.t("preset"), selection: $options.preset) {
                    ForEach(PDFPreset.allCases) { value in Text(value.title).tag(value).accessibilityIdentifier("preset-" + value.rawValue) }
                }.accessibilityIdentifier("pdf-preset")
                    .onChange(of: options.preset) { _, preset in
                        options.amounts = false
                        options.notes = false
                        options.people = false
                        options.address = false
                        options.serial = false
                        options.attachments = false
                        byDate = preset != .sale
                        start = model.day.adding(.month, preset == .service ? -3 : -6).date
                    }
                Toggle(L.t("date.range"), isOn: $byDate).accessibilityIdentifier("pdf-date-range")
                if byDate {
                    DatePicker(L.t("start.date"), selection: $start, displayedComponents: .date).accessibilityIdentifier("pdf-start")
                    DatePicker(L.t("end.date"), selection: $end, displayedComponents: .date).accessibilityIdentifier("pdf-end")
                }
                ForEach(model.rooms) { room in
                    Toggle(room.name, isOn: Binding(get: { options.rooms.contains(room.id) }, set: {
                        if $0 { options.rooms.insert(room.id) } else { options.rooms.remove(room.id) }
                    })).accessibilityIdentifier("pdf-room-" + room.id.uuidString)
                }
                Text(L.t("pdf.rooms.note")).font(.caption).foregroundStyle(Palette.muted)
                if model.entitlement.hasPro {
                    Toggle(L.t("project.includePDF"), isOn: $options.projects).accessibilityIdentifier("pdf-projects")
                }
            }
            Divider()
            Toggle(L.t("address"), isOn: $options.address).accessibilityIdentifier("pdf-address")
            Toggle(L.t("field.serial"), isOn: $options.serial).accessibilityIdentifier("pdf-serial")
            Toggle(L.t("pdf.people"), isOn: $options.people).accessibilityIdentifier("pdf-people")
            Toggle(L.t("amount"), isOn: $options.amounts).accessibilityIdentifier("pdf-amounts")
            Toggle(L.t("field.notes"), isOn: $options.notes).accessibilityIdentifier("pdf-notes")
            Toggle(L.t("attachments"), isOn: $options.attachments).accessibilityIdentifier("pdf-attachments")
            Text(L.t("pdf.privacy.note")).font(.caption).foregroundStyle(Palette.muted)
        }.padding(13).card()
    }

    private var spendingContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 9) {
                Stepper(L.t("year") + " " + String(year), value: $year, in: 1900...model.day.year).accessibilityIdentifier("spending-year")
                Picker(L.t("houses"), selection: $house) {
                    Text(L.t("all.houses")).tag(nil as UUID?).accessibilityIdentifier("spending-house-all")
                    ForEach(model.archive.houses) { home in
                        Text(home.name).tag(Optional(home.id)).accessibilityIdentifier("spending-house-" + home.id.uuidString)
                    }
                }.accessibilityIdentifier("spending-house")
                Picker(L.t("type"), selection: $kind) {
                    Text(L.t("all")).tag(nil as RecordKind?).accessibilityIdentifier("spending-kind-all")
                    ForEach(RecordKind.allCases) { category in
                        Text(category.title).tag(Optional(category)).accessibilityIdentifier("spending-kind-" + category.rawValue)
                    }
                }.accessibilityIdentifier("spending-kind")
                if model.entitlement.hasPro {
                    Toggle(L.t("project.groupReport"), isOn: $groupByProject)
                        .accessibilityIdentifier("spending-group-project")
                }
            }.padding(12).card()
            ActionButton(title: L.t("generate.report"), icon: "chart.bar.xaxis", id: "generate-spending", action: makeReport)
                if generated && reportRows.isEmpty { EmptyIllustration(title: L.t("spending.empty"), image: "emptySpendingReport") }
            ForEach(reportRows) { row in
                IconRow(title: row.amount.formatted(.currency(code: row.currency)),
                        subtitle: ([row.house, row.kind.title] + [row.project].compactMap { $0 }).joined(separator: " · "),
                        icon: row.kind.icon, color: Palette.forRecord(row.kind), chevron: false).card()
            }
        }
    }

    private var attachmentContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(attachments) { media in
                IconRow(title: media.name, icon: "paperclip", color: Palette.blue, chevron: false).card()
            }
            if !generated {
                ActionButton(title: L.t("feature.attachments"), icon: "square.and.arrow.up", id: "generate-attachments") {
                    model.act { output = try model.generate(.attachments, confirmed: true) { try Documents.attachmentFiles(attachments) }; generated = true }
                }.disabled(attachments.isEmpty)
            }
        }
    }

    private var attachments: [Media] {
        let ids = isRecord ? model.archive.log.first { $0.id == subject }?.media : model.items.first { $0.id == subject }?.media
        return model.archive.media.filter { ids?.contains($0.id) == true }
    }

    private func makePDF() {
        model.act {
            if renovation != nil && !model.entitlement.hasPro { throw HomeError.premium }
            if let renovation, !model.projects.contains(where: { $0.id == renovation }) { throw HomeError.missing }
            let value = currentPDFOptions
            let isUpdate = generated
            let work = {
                let content = PDFContent(archive: model.archive, house: model.house, options: value, today: model.day)
                let bytes = try Documents.pdf(content, paper: value.paper)
                return (bytes, try Documents.file(bytes, name: "HomeLog-handover.pdf"))
            }
            let (bytes, url) = try isUpdate ? work() : model.generate(.pdf, confirmed: true, work: work)
            pdfBytes = bytes
            output = [url]
            renderedOptions = value
            generated = true
        }
    }

    private func makeReport() {
        if generated && !model.entitlement.hasPro {
            model.present(.paywall)
            return
        }
        model.act {
            let entries = model.archive.log.filter {
                $0.day.year == year && (house == nil || $0.homeID == house) && (kind == nil || $0.kind == kind) && $0.amount != nil
            }
            guard !entries.isEmpty else { model.notice = L.t("spending.empty"); return }
            let work = {
                let rows = SpendingRow.summarize(entries, houses: model.archive.houses,
                                                projectArchive: groupByProject && model.entitlement.hasPro ? model.archive : nil)
                let csv = SpendingRow.csv(rows, year: year, includeProjects: groupByProject && model.entitlement.hasPro)
                return (rows, try Documents.file(Data(csv.utf8), name: "HomeLog-spending-\(year).csv"))
            }
            let (rows, url) = try model.generate(.spending, confirmed: true, work: work)
            reportRows = rows
            renderedProjectGrouping = groupByProject
            output = [url]
            generated = true
        }
    }
}

struct SpendingRow: Identifiable {
    struct Key: Hashable {
        let houseID: UUID
        let kind: RecordKind
        let currency: String
        let projectID: UUID?
    }
    let id: Key
    let house: String
    let amount: Decimal
    var project: String?
    var currency: String { id.currency }
    var kind: RecordKind { id.kind }
    private var sortKey: (String, String, String, String, String, String) {
        (house, project ?? "", kind.rawValue, currency, id.houseID.uuidString, id.projectID?.uuidString ?? "")
    }

    static func summarize(_ log: [LogEntry], houses: [House], projectArchive: Archive? = nil) -> [Self] {
        let projects = Dictionary(uniqueKeysWithValues: (projectArchive?.projects ?? []).map { ($0.id, $0.name) })
        let assignments = Dictionary(uniqueKeysWithValues: (projectArchive?.projectBudget ?? []).compactMap { item in
            item.entryID.map { ($0, item.projectID) }
        })
        let groups = Dictionary(grouping: log) {
            Key(houseID: $0.homeID, kind: $0.kind, currency: $0.currency, projectID: assignments[$0.id])
        }
        return groups.map { key, entries in
            Self(id: key, house: houses.first { $0.id == key.houseID }?.name ?? L.t("my.home"),
                 amount: entries.reduce(Decimal.zero) { $0 + ($1.amount ?? 0) },
                 project: key.projectID.flatMap { projects[$0] } ?? (projectArchive == nil ? nil : L.t("project.unassigned")))
        }.sorted { $0.sortKey < $1.sortKey }
    }

    static func csv(_ rows: [Self], year: Int, includeProjects: Bool = false) -> String {
        func quote(_ value: String) -> String {
            let risk = value.drop(while: \.isWhitespace).first.map { "=+-@".contains($0) } ?? false
            return "\"" + (risk ? "'" : "") + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let headers = [L.t("year"), L.t("houses")] + (includeProjects ? [L.t("project.link")] : [])
            + [L.t("type"), L.t("currency"), L.t("amount")]
        var lines = [headers.map(quote).joined(separator: ",")]
        for row in rows {
            let fields = [String(year), quote(row.house)] + (includeProjects ? [quote(row.project ?? "")] : [])
                + [quote(row.kind.title), quote(row.currency), NSDecimalNumber(decimal: row.amount).stringValue]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
