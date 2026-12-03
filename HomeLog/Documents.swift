import CoreText
import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension UTType {
    static let homeBackup = UTType(exportedAs: "com.hgsldswk.homelog.backup", conformingTo: .json)
}

enum FileAccess {
    static func read(_ url: URL, limit: Int) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while data.count <= limit {
            guard let chunk = try handle.read(upToCount: min(1 << 20, limit + 1 - data.count)), !chunk.isEmpty else { return data }
            data.append(chunk)
        }
        throw HomeError.tooLarge
    }

    static func folder() throws -> URL {
        let directory = URL.temporaryDirectory.appendingPathComponent("HomeLog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    static func safeName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-"))
        let clean = String(String.UnicodeScalarView(name.unicodeScalars.filter(allowed.contains)))
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return clean.isEmpty ? "attachment" : String(clean.prefix(85))
    }
}

struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.homeBackup, .json]
    var data = Data()

    init(data: Data = Data()) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let content = configuration.file.regularFileContents else { throw HomeError.invalid }
        data = content
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

enum PaperSize: String, CaseIterable, Identifiable {
    case letter, a4
    var id: Self { self }
    var title: String { self == .letter ? L.t("paper.letter") : "A4" }
    var bounds: CGRect { self == .letter ? CGRect(x: 0, y: 0, width: 612, height: 792) : CGRect(x: 0, y: 0, width: 595, height: 842) }
}

enum PDFPreset: String, CaseIterable, Identifiable {
    case sale, rental, service
    var id: Self { self }
    var title: String { L.t("preset." + rawValue) }
}

struct PDFOptions: Equatable {
    var paper: PaperSize = Locale.current.region?.identifier == "US" || Locale.current.region?.identifier == "CA" ? .letter : .a4
    var preset: PDFPreset = .sale
    var rooms: Set<UUID> = []
    var start: CivilDay? = nil
    var end: CivilDay? = nil
    var address = false
    var serial = false
    var people = false
    var amounts = false
    var notes = false
    var attachments = false
    var projects = false
    var projectID: UUID?
}

struct PDFContent {
    struct Line {
        let text: String
        var heading = false
    }
    let lines: [Line]
    let media: [Media]

    init(archive: Archive, house: House, options: PDFOptions, today: CivilDay = CivilDay()) {
        var hidden = [String]()
        if !options.address { hidden += archive.houses.map(\.address) }
        if !options.people { hidden += archive.houses.flatMap { [$0.owner, $0.contact] } }
        if !options.serial { hidden += archive.items.map { $0[.serial] } }
        hidden = Array(Set(hidden.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }))
            .sorted { $0.count > $1.count }
        func safe(_ text: String) -> String {
            hidden.reduce(text) { result, secret in
                result.replacingOccurrences(of: secret, with: "•••", options: [.caseInsensitive, .diacriticInsensitive])
            }
        }
        var output = [Line(text: L.t(options.projectID == nil ? "feature.pdf" : "project.pdf"), heading: true),
                      Line(text: safe(house.name)), Line(text: L.t("generated") + " " + today.formatted)]
        if options.address && !house.address.isEmpty { output.append(Line(text: L.t("address") + " · " + safe(house.address))) }
        if options.people {
            for (label, value) in [("owner", house.owner), ("contact", house.contact)] where !value.isEmpty {
                output.append(Line(text: L.t(label) + " · " + safe(value)))
            }
        }
        let rooms = archive.rooms.filter { $0.homeID == house.id && (options.rooms.isEmpty || options.rooms.contains($0.id)) }
        var files: [UUID] = []
        let groups = rooms.map { (Optional($0.id), $0.name) } + (options.rooms.isEmpty ? [(nil, L.t("no.room"))] : [])
        for (room, name) in groups where options.projectID == nil {
            let items = archive.items.filter { item in
                item.homeID == house.id && !item.archived &&
                (item.roomID == room || (room.map { (item.extraRoomIDs ?? []).contains($0) } ?? false))
            }
            let tasks = archive.tasks.filter { $0.homeID == house.id && $0.roomID == room && $0.enabled }
                .sorted { $0.due < $1.due }
            let entries = archive.log.filter {
                $0.homeID == house.id && $0.roomID == room
                    && $0.day >= (options.start ?? today.adding(.year, -1)) && $0.day <= (options.end ?? today)
            }.sorted { $0.day > $1.day }
            if items.isEmpty && tasks.isEmpty && entries.isEmpty && room == nil { continue }
            output.append(Line(text: safe(name), heading: true))
            for item in items {
                output.append(Line(text: safe(item.name) + " · " + item.kind.title, heading: true))
                for field in item.kind.fields where !item[field].isEmpty {
                    if field == .serial && !options.serial { continue }
                    if (field == .notes || field == .manual) && !options.notes { continue }
                    output.append(Line(text: field.title + " · " + safe(item[field])))
                }
                if let purchase = item.purchase { output.append(Line(text: L.t("purchase.date") + " · " + purchase.formatted)) }
                if let installed = item.installed {
                    output.append(Line(text: L.t(item.kind == .paint ? "paint.date" : "installed.date") + " · " + installed.formatted))
                }
                if let expiry = item.warranty {
                    output.append(Line(text: L.t("warranty") + " · " + expiry.formatted + " · " + L.t(expiry < today ? "expired" : "covered")))
                }
                if options.attachments { files += item.media }
            }
            if !tasks.isEmpty { output.append(Line(text: L.t("next"), heading: true)) }
            for task in tasks { output.append(Line(text: task.due.formatted + " · " + safe(task.title) + " · " + task.cycle.title)) }
            if !entries.isEmpty { output.append(Line(text: L.t("log"), heading: true)) }
            for entry in entries {
                var parts = [entry.day.formatted, entry.kind.title, safe(entry.title)]
                if options.amounts, let amount = entry.amount {
                    parts.append(amount.formatted(.currency(code: entry.currency)))
                }
                if options.people && !entry.vendor.isEmpty { parts.append(safe(entry.vendor)) }
                if options.notes && !entry.notes.isEmpty { parts.append(safe(entry.notes)) }
                output.append(Line(text: parts.joined(separator: " · ")))
                if options.attachments { files += entry.media }
            }
        }
        if options.projects || options.projectID != nil {
            let projects = archive.projects.filter { project in
                project.homeID == house.id && (options.projectID.map { $0 == project.id } ??
                    (options.rooms.isEmpty || project.roomID.map(options.rooms.contains) == true))
            }.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
            for project in projects {
                let summary = RenovationSummary(project, archive: archive)
                output.append(Line(text: safe(project.name) + " · " + project.status.title, heading: true))
                let plan = [project.start?.formatted, project.end?.formatted].compactMap { $0 }.joined(separator: " – ")
                if !plan.isEmpty { output.append(Line(text: L.t("project.planned") + " · " + plan)) }
                if let date = project.finished { output.append(Line(text: L.t("project.actual") + " · " + date.formatted)) }
                if options.notes && !project.notes.isEmpty { output.append(Line(text: safe(project.notes))) }
                output.append(Line(text: L.f("project.progress", summary.completed, summary.tasks.count)))
                for task in summary.tasks {
                    var fields = [safe(task.title), L.t(task.done == nil ? "project.openTask" : "completed")]
                    if let due = task.due { fields.append(L.t("project.planned") + " " + due.formatted) }
                    if let done = task.done { fields.append(L.t("project.actual") + " " + done.formatted) }
                    if options.notes && !task.notes.isEmpty { fields.append(safe(task.notes)) }
                    output.append(Line(text: fields.joined(separator: " · ")))
                }
                output.append(Line(text: L.t("project.budget"), heading: true))
                for (key, amount) in [("project.totalBudget", project.budget), ("project.estimated", summary.estimated),
                                      ("project.spent", summary.spent), ("project.remaining", summary.remaining)] {
                    output.append(Line(text: L.t(key) + " · " + summary.money(amount)))
                }
                for item in summary.items {
                    let entry = item.entryID.flatMap { summary.expenses[$0] }
                    let cost = entry?.amount
                    var fields = [safe(item.category),
                                  L.f("project.budgetLine", summary.money(item.estimate),
                                      cost.map { summary.money($0) } ?? L.t("project.noExpense"))]
                    if let cost { fields.append(L.t("project.variance") + " " + summary.money(cost - item.estimate)) }
                    if options.notes && !item.notes.isEmpty { fields.append(safe(item.notes)) }
                    output.append(Line(text: fields.joined(separator: " · ")))
                    if options.attachments { files += entry?.media ?? [] }
                }
                output.append(Line(text: L.t("project.timeline"), heading: true))
                for event in summary.timeline {
                    var fields = [safe(event.title)]
                    if let planned = event.planned { fields.append(L.t("project.planned") + " " + planned.formatted) }
                    if let actual = event.actual { fields.append(L.t("project.actual") + " " + actual.formatted) }
                    if options.notes, let notes = event.milestone?.notes, !notes.isEmpty { fields.append(safe(notes)) }
                    output.append(Line(text: fields.joined(separator: " · ")))
                }
            }
        }
        lines = output
        media = archive.media.filter { files.contains($0.id) }
    }
}

enum Documents {
    @MainActor
    static func pdf(_ content: PDFContent, paper: PaperSize) throws -> Data {
        guard !content.lines.isEmpty else { throw HomeError.invalid }
        let bounds = paper.bounds
        let margin: CGFloat = 42
        let width = bounds.width - 2 * margin
        let textHeight = bounds.height - 2 * margin
        let attributed = NSMutableAttributedString(string: "")
        for line in content.lines {
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = line.heading ? 9 : 5
            paragraph.paragraphSpacingBefore = line.heading ? 9 : 0
            attributed.append(NSAttributedString(string: line.text + "\n", attributes: [
                .font: UIFont.systemFont(ofSize: line.heading ? 15 : 11, weight: line.heading ? .semibold : .regular),
                .foregroundColor: line.heading ? UIColor(Palette.forest) : UIColor(Palette.ink),
                .paragraphStyle: paragraph
            ]))
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let framePath = CGPath(rect: CGRect(x: margin, y: margin, width: width, height: textHeight), transform: nil)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        var complete = false
        let data = renderer.pdfData { context in
            var page = 0
            var position = 0
            func begin() {
                context.beginPage()
                page += 1
                let footer = NSAttributedString(string: "\(page)", attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)])
                footer.draw(at: CGPoint(x: bounds.midX, y: bounds.height - 27))
            }
            while position < attributed.length {
                let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: position, length: 0), framePath, nil)
                let visible = CTFrameGetVisibleStringRange(frame)
                guard visible.length > 0 else { return }
                begin()
                let cg = context.cgContext
                cg.saveGState()
                cg.textMatrix = .identity
                cg.translateBy(x: 0, y: bounds.height)
                cg.scaleBy(x: 1, y: -1)
                CTFrameDraw(frame, cg)
                cg.restoreGState()
                position = visible.location + visible.length
            }
            for media in content.media {
                guard let image = UIImage(data: media.bytes)
                    ?? PDFDocument(data: media.bytes)?.page(at: 0)?.thumbnail(of: CGSize(width: 375, height: 510), for: .mediaBox) else { continue }
                begin()
                let title = NSAttributedString(string: L.t("attachment.excerpt"), attributes: [.font: UIFont.boldSystemFont(ofSize: 13)])
                title.draw(at: CGPoint(x: margin, y: margin))
                let size = image.size
                let scale = min(width / max(1, size.width), (textHeight - 30) / max(1, size.height))
                image.draw(in: CGRect(x: margin, y: margin + 25, width: size.width * scale, height: size.height * scale))
            }
            complete = true
        }
        guard complete, let doc = PDFDocument(data: data), doc.pageCount > 0 else { throw HomeError.invalid }
        return data
    }

    static func file(_ data: Data, name: String) throws -> URL {
        let url = try FileAccess.folder().appendingPathComponent(name)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    static func attachmentFiles(_ media: [Media]) throws -> [URL] {
        guard !media.isEmpty else { throw HomeError.missing }
        let directory = try FileAccess.folder()
        do {
            return try media.enumerated().map { index, item in
                let url = directory.appendingPathComponent("\(index + 1)-" + FileAccess.safeName(item.name))
                try item.bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                return url
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}

struct PDFPreview: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = UIColor(Palette.paper)
        view.autoScales = true
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if context.coordinator.bytes != data {
            context.coordinator.bytes = data
            view.document = PDFDocument(data: data)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var bytes = Data() }
}

struct MediaPreviewLink: View {
    let media: Media

    var body: some View {
        NavigationLink {
            Group {
                if let image = UIImage(data: media.bytes) {
                    ScrollView { Image(uiImage: image).resizable().scaledToFit().padding(12) }
                } else if PDFDocument(data: media.bytes) != nil {
                    PDFPreview(data: media.bytes)
                } else if let text = String(data: media.bytes, encoding: .utf8) {
                    ScrollView { Text(text).textSelection(.enabled).padding(12) }
                } else {
                EmptyIllustration(title: L.t("error.invalid"), image: "invalidAttachmentDocument")
                }
            }.navigationTitle(media.name).navigationBarTitleDisplayMode(.inline).homeBack()
        } label: {
            Label(media.name, systemImage: "paperclip").frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityIdentifier("preview-media-" + media.id.uuidString)
    }
}
