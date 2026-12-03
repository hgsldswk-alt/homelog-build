import PhotosUI
import SwiftUI
import Vision

struct CareCalendarView: View {
    @EnvironmentObject private var model: HomeModel
    @State private var selected: CivilDay?
    @State private var month: CivilDay?
    @State private var showsMonth = true

    private var shown: CivilDay { month ?? model.day }
    private var first: CivilDay { CivilDay(year: shown.year, month: shown.month, day: 1) ?? shown }
    private var events: [CareCalendarEvent] {
        CareCalendarEvent.month(shown, home: model.house.id, archive: model.archive, today: model.day)
    }

    var body: some View {
        let days = Dictionary(grouping: events, by: \.day)
        let visible = showsMonth ? days[selected ?? model.day, default: []] : events
        CareToolPage(title: L.t("care.calendar")) {
            monthHeader
            Picker(L.t("calendar.display"), selection: $showsMonth) {
                Text(L.t("calendar.month")).tag(true)
                Text(L.t("calendar.agenda")).tag(false)
            }.pickerStyle(.segmented).accessibilityIdentifier("calendar-display")
            if showsMonth { grid(days) }
            SectionTitle(title: showsMonth ? (selected ?? model.day).formatted : L.t("calendar.agenda"))
            if visible.isEmpty { EmptyIllustration(title: L.t("calendar.empty"), image: "heroHouse") }
            ForEach(visible) { event in eventRow(event) }
        }
    }

    private var monthHeader: some View {
        HStack {
            IconButton(label: L.t("calendar.previous"), icon: "chevron.left", id: "calendar-previous") { move(-1) }
            Spacer()
            Text(first.date.formatted(.dateTime.year().month(.wide)))
                .font(.title3.bold()).accessibilityIdentifier("calendar-month")
            Spacer()
            IconButton(label: L.t("calendar.next"), icon: "chevron.right", id: "calendar-next") { move(1) }
        }.card()
    }

    private func move(_ offset: Int) {
        let date = first.adding(.month, offset)
        month = date
        selected = date.year == model.day.year && date.month == model.day.month ? model.day : date
    }

    private func grid(_ events: [CivilDay: [CareCalendarEvent]]) -> some View {
        let calendar = Calendar(identifier: .gregorian)
        let weekStart = Calendar.current.firstWeekday - 1
        let offset = (calendar.component(.weekday, from: first.date) - 1 - weekStart + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: first.date)?.count ?? 31
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 3) {
            ForEach((0..<7).map { "weekday-\($0)" }, id: \.self) { key in
                let day = Int(key.dropFirst(8)) ?? 0
                Text(calendar.veryShortStandaloneWeekdaySymbols[(day + weekStart) % 7])
                    .font(.caption.bold()).foregroundStyle(Palette.muted).accessibilityHidden(true)
            }
            ForEach((0..<offset).map { "pad-\($0)" }, id: \.self) { _ in Color.clear.frame(height: 1).accessibilityHidden(true) }
            ForEach(0..<count, id: \.self) { index in
                let date = first.adding(.day, index)
                let active = date == (selected ?? model.day)
                let count = events[date, default: []].count
                Button { selected = date } label: {
                    VStack(spacing: 3) {
                        Text(date.day.formatted()).font(.system(.subheadline, design: .rounded, weight: .semibold))
                        Circle().fill(count == 0 ? .clear : (active ? .white : Palette.blue)).frame(width: 5, height: 5)
                    }.frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(active ? .white : Palette.ink)
                        .background(active ? Palette.green : (date == model.day ? Palette.mist : .clear), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(date.formatted)
                    .accessibilityValue(L.f("calendar.events", count))
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("calendar-day-\(date.day)")
            }
        }.padding(9).card()
    }

    private func eventRow(_ event: CareCalendarEvent) -> some View {
        let task = model.tasks.first { $0.id == event.subject }
        return HStack(spacing: 0) {
            Button {
                switch event.kind {
                case .planned, .forecast:
                    if let task { model.present(.task(task)) }
                case .completed:
                    if let entry = model.archive.log.first(where: { $0.id == event.subject }) { model.present(.entry(entry)) }
                case .warranty: model.go(.device(event.subject))
                case .project:
                    if let project = event.projectID { model.openProject(project) }
                }
            } label: {
                IconRow(title: event.title, subtitle: event.day.formatted + " · " + L.t("calendar." + event.kind.rawValue),
                        icon: event.kind == .completed ? "checkmark.circle" : "calendar", color: Palette.blue)
            }.buttonStyle(.plain)
            if let task, event.kind == .planned, task.due <= model.day, model.canEdit {
                IconButton(label: L.t("complete"), icon: "checkmark", id: "calendar-complete-" + task.id.uuidString) {
                    model.complete(task)
                }.padding(.trailing, 6)
            }
        }.card()
    }
}

struct CareSuggestionsView: View {
    @EnvironmentObject private var model: HomeModel
    @AppStorage("careSuggestionRegion") private var region: TemplateRegion = Locale.current.region?.identifier == "JP" ? .japan : .northAmerica
    @AppStorage("careSuggestionFocus") private var storedFocus = ""

    private var focus: Binding<HomeService?> {
        Binding(get: { HomeService(rawValue: storedFocus) }, set: { storedFocus = $0?.rawValue ?? "" })
    }

    var body: some View {
        let suggestions = CareSuggestion.recommendations(house: model.house, archive: model.archive, today: model.day,
                                                        region: region, focus: focus.wrappedValue)
        CareToolPage(title: L.t("suggest.title")) {
            IconRow(title: model.house.name, subtitle: model.house.building?.title ?? L.t("suggest.profile"),
                    icon: "house", chevron: false).card()
            HStack {
                Picker(L.t("suggest.region"), selection: $region) {
                    ForEach(TemplateRegion.allCases) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("suggest-region")
                Spacer()
                Picker(L.t("suggest.focus"), selection: focus) {
                    Text(L.t("all")).tag(HomeService?.none)
                    ForEach(HomeService.allCases) { Text($0.title).tag(Optional($0)) }
                }.accessibilityIdentifier("suggest-focus")
            }.card()
            if suggestions.isEmpty { EmptyIllustration(title: L.t("suggest.empty"), image: "heroHouse") }
            ForEach(suggestions) { suggestion in
                VStack(alignment: .leading, spacing: 8) {
                    IconRow(title: suggestion.title, subtitle: suggestion.detail,
                            icon: suggestion.action == .project ? "hammer" : "calendar.badge.plus",
                            color: suggestion.action == .project ? Palette.clay : Palette.green, chevron: false)
                    ActionButton(title: L.t(suggestion.action == .project ? "suggest.add.project" : "add.task"), icon: "plus",
                                 id: "apply-" + suggestion.id, primary: false) { apply(suggestion) }
                        .disabled(!model.canEdit || (suggestion.action == .project && !model.ownsHouse))
                }.padding(8).card()
            }
        }
    }

    private func apply(_ suggestion: CareSuggestion) {
        model.act {
            switch suggestion.action {
            case let .maintenance(cycle):
                var task = CareTask(homeID: model.house.id, roomID: suggestion.device?.roomID,
                                    deviceID: suggestion.device?.id, title: suggestion.title)
                task.cycle = cycle
                task.due = suggestion.day
                try model.saveTask(task)
                model.notify(L.t("suggest.saved"))
            case .project:
                var project = RenovationProject(homeID: model.house.id, name: suggestion.title)
                project.notes = suggestion.detail
                project.start = suggestion.day
                try model.saveProject(project)
                model.notify(L.t("suggest.saved"))
            }
        }
    }
}

struct FaultGuideView: View {
    @EnvironmentObject private var model: HomeModel
    @State private var symptom = ""
    @State private var selected: FaultAdvice?
    @State private var photo: PhotosPickerItem?
    @State private var photoText = ""
    @State private var photoStatus = ""
    @State private var analyzing = false
    @State private var device: UUID?

    private var equipment: [ArchiveItem] { model.items.filter { $0.kind == .appliance && !$0.archived } }
    private var selectedDevice: ArchiveItem? { equipment.first { $0.id == device } }

    var body: some View {
        CareToolPage(title: L.t("fault.title")) {
            VStack(alignment: .leading, spacing: 8) {
                TextField(L.t("fault.prompt"), text: $symptom, axis: .vertical)
                    .lineLimit(2...5).accessibilityIdentifier("fault-symptom")
                Picker(L.t("fault.category"), selection: $selected) {
                    Text(L.t("fault.auto")).tag(FaultAdvice?.none)
                    ForEach(FaultAdvice.allCases.filter { $0 != .unknown }) { Text($0.title).tag(Optional($0)) }
                }.accessibilityIdentifier("fault-category")
                if !equipment.isEmpty {
                    Picker(L.t("devices"), selection: $device) {
                        Text(L.t("fault.auto")).tag(UUID?.none)
                        ForEach(equipment) { Text($0.name).tag(Optional($0.id)) }
                    }.accessibilityIdentifier("fault-device")
                }
                PhotosPicker(selection: $photo, matching: .images) {
                    Label(L.t("fault.photo"), systemImage: "photo").frame(minHeight: 44)
                }.accessibilityIdentifier("fault-photo")
                if analyzing { ProgressView() }
                if !photoStatus.isEmpty { Text(photoStatus).font(.footnote).foregroundStyle(Palette.muted) }
            }.padding(14).card()
            if !symptom.cleaned.isEmpty || selected != nil || !photoText.isEmpty || selectedDevice != nil { result }
            else { EmptyIllustration(title: L.t("fault.empty"), image: "taskTools") }
        }
        .task(id: photo) { await analyze(photo) }
    }

    private var result: some View {
        let answer = FaultAdvice.resolve(text: symptom, photoText: photoText, selected: selected, appliance: selectedDevice?.name)
        return VStack(alignment: .leading, spacing: 10) {
            Label(answer.title, systemImage: answer.urgent ? "exclamationmark.triangle.fill" : "wrench.and.screwdriver")
                .font(.headline).foregroundStyle(answer.urgent ? Palette.brick : Palette.green)
                .accessibilityIdentifier("fault-answer-" + answer.rawValue)
            Text(answer.guidance).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            if let item = selectedDevice {
                Button { model.go(.device(item.id)) } label: {
                    IconRow(title: item.name, subtitle: item[.model], icon: item.kind.icon)
                }.buttonStyle(.plain).accessibilityIdentifier("fault-device-details")
            }
            if model.ownsHouse && model.canEdit {
                ActionButton(title: L.t("fault.project"), icon: "hammer", id: "fault-to-project", primary: false) {
                    guard model.canAddProject else { model.present(.paywall); return }
                    var project = RenovationProject(homeID: model.house.id, roomID: selectedDevice?.roomID, name: answer.title)
                    project.notes = [selectedDevice?.name ?? "", symptom.cleaned, answer.guidance].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    model.present(.project(project))
                }
            }
            Button { model.go(.contractors) } label: {
                IconRow(title: L.t("contractor.title"), icon: "person.crop.rectangle", color: Palette.clay)
            }.buttonStyle(.plain).accessibilityIdentifier("fault-find-contractor")
        }.padding(14).card()
    }

    private func analyze(_ selection: PhotosPickerItem?) async {
        photoText = ""
        photoStatus = ""
        analyzing = selection != nil
        guard let selection else { return }
        do {
            guard let image = try await selection.loadTransferable(type: Data.self), image.count <= Backup.mediaLimit else { throw HomeError.tooLarge }
            let text = try await Task.detached(priority: .userInitiated) { try FaultPhoto.read(image) }.value
            guard !Task.isCancelled else { return }
            photoText = text
            photoStatus = L.t(text.isEmpty ? "fault.photo.empty" : "fault.photo.ready")
        } catch {
            guard !Task.isCancelled else { return }
            photoStatus = L.t("fault.photo.failed")
        }
        analyzing = false
    }
}

private enum FaultPhoto {
    static func read(_ bytes: Data) throws -> String {
        let text = VNRecognizeTextRequest()
        let supported = (try? text.supportedRecognitionLanguages()) ?? []
        let preferred = ["en-US", "zh-Hans", "zh-Hant", "ja-JP"].filter(supported.contains)
        if !preferred.isEmpty { text.recognitionLanguages = preferred }
        let objects = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(data: bytes, options: [:])
        try handler.perform([text])
        try? handler.perform([objects])
        let labels = (objects.results ?? []).filter { $0.confidence >= 0.35 }.prefix(4)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
        return ((text.results ?? []).compactMap { $0.topCandidates(1).first?.string } + labels).joined(separator: " ")
    }
}

struct CareToolPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12, content: content).page()
        }.background(Palette.paper).homeBack()
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}
