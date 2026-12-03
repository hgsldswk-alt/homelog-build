import ContactsUI
import SwiftUI

struct ContractorView: View {
    enum Editor: Identifiable {
        case contractor(LocalContractor), quote(ServiceQuote)
        var id: UUID {
            switch self { case let .contractor(value): value.id; case let .quote(value): value.id }
        }
    }

    @EnvironmentObject private var model: HomeModel
    @State private var service: HomeService?
    @State private var area = ""
    @State private var request = ""
    @State private var editor: Editor?

    var body: some View {
        CareToolPage(title: L.t("contractor.title")) {
            requestCard
            matchingCard
            SectionTitle(title: L.t("quote.compare"))
            let groups = ServiceQuote.compare(model.archive.quotes ?? [], home: model.house.id)
            if groups.isEmpty { EmptyIllustration(title: L.t("quote.empty"), image: "emptyLogNotebook") }
            ForEach(groups) { group in comparison(group) }
            ActionButton(title: L.t("quote.add"), icon: "plus", id: "quote-add") { editQuote() }.disabled(!model.canEdit)
        }
        .sheet(item: $editor) { value in
            switch value {
            case let .contractor(contractor): ContractorEditor(value: contractor).environmentObject(model)
            case let .quote(quote): QuoteEditor(value: quote).environmentObject(model)
            }
        }
        .onChange(of: editor != nil) { _, open in model.serviceEditorOpen = open }
        .onDisappear { model.serviceEditorOpen = false }
    }

    private var requestCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: L.t("contractor.request"))
            TextField(L.t("contractor.request.prompt"), text: $request, axis: .vertical)
                .lineLimit(2...4).accessibilityIdentifier("contractor-request")
            ShareLink(item: [L.t("contractor.request"), service?.title ?? "", area.cleaned, request.cleaned]
                .filter { !$0.isEmpty }.joined(separator: "\n")) {
                Label(L.t("contractor.send"), systemImage: "square.and.arrow.up").frame(minHeight: 44)
            }.disabled(request.cleaned.isEmpty).accessibilityIdentifier("contractor-send-request")
        }.padding(14).card()
    }

    private var matchingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: L.t("contractor.matches"))
            Text(L.t("contractor.source")).font(.footnote).foregroundStyle(Palette.muted)
            Picker(L.t("contractor.service"), selection: $service) {
                Text(L.t("all")).tag(HomeService?.none)
                ForEach(HomeService.allCases) { Text($0.title).tag(Optional($0)) }
            }
            TextField(L.t("contractor.area"), text: $area).textContentType(.addressCity).accessibilityIdentifier("contractor-area")
            let matches = LocalContractor.matches(home: model.house.id, service: service, area: area, archive: model.archive)
            if matches.isEmpty { Text(L.t("contractor.empty")).foregroundStyle(Palette.muted).font(.subheadline) }
            ForEach(matches) { value in matchRow(value) }
            ActionButton(title: L.t("contractor.add"), icon: "person.badge.plus", id: "contractor-add", primary: false) {
                editor = .contractor(LocalContractor(homeID: model.house.id, service: service ?? .general, area: area.cleaned))
            }.disabled(!model.canEdit)
        }.padding(12).card()
    }

    private func matchRow(_ value: LocalContractor) -> some View {
        HStack(spacing: 4) {
            Button { editor = .contractor(value) } label: {
                IconRow(title: value.name, subtitle: [value.service.title, value.area].filter { !$0.isEmpty }.joined(separator: " · "),
                        icon: value.service.icon, color: Palette.clay)
            }.buttonStyle(.plain).disabled(!model.canEdit)
            if let url = LogView.contactURL(value.contact) {
                Link(destination: url) {
                    Image(systemName: value.contact.contains("@") ? "envelope" : "phone").frame(width: 44, height: 44)
                }.accessibilityLabel(value.contact)
            }
            IconButton(label: L.t("quote.add"), icon: "plus", id: "quote-provider-" + value.id.uuidString) {
                editQuote(provider: value.name)
            }.disabled(!model.canEdit)
        }
    }

    private func comparison(_ group: ServiceQuote.Comparison) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(title: group.request, detail: group.currency)
            ForEach(group.quotes) { value in
                Button { editor = .quote(value) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        IconRow(title: value.provider, subtitle: L.money(value.amount, currency: value.currency),
                                icon: "receipt", color: Palette.blue, chevron: model.canEdit)
                        if let available = value.available { Text(L.f("quote.available.date", available.formatted)) }
                        if !value.terms.isEmpty { Text(value.terms) }
                    }.font(.footnote).foregroundStyle(Palette.muted)
                }.buttonStyle(.plain).disabled(!model.canEdit).accessibilityIdentifier("quote-" + value.id.uuidString)
            }
            ActionButton(title: L.t("quote.add"), icon: "plus", id: "quote-group-" + group.id, primary: false) {
                editor = .quote(ServiceQuote(homeID: model.house.id, request: group.request, currency: group.currency))
            }.disabled(!model.canEdit)
        }.padding(12).card()
    }

    private func editQuote(provider: String = "") {
        editor = .quote(ServiceQuote(homeID: model.house.id, request: request.cleaned, provider: provider))
    }
}

private struct ContractorEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State var value: LocalContractor
    @State private var contacts = false

    init(value: LocalContractor) { _value = State(initialValue: value) }

    var body: some View {
        LocalServiceEditor(title: L.t("contractor.add"), canSave: value.valid, onSave: save,
                           canDelete: (model.archive.contractors ?? []).contains { $0.id == value.id }) {
            TextField(L.t("contractor.name"), text: $value.name).accessibilityIdentifier("contractor-name")
            Picker(L.t("contractor.service"), selection: $value.service) {
                ForEach(HomeService.allCases) { Text($0.title).tag($0) }
            }
            TextField(L.t("contractor.area"), text: $value.area).textContentType(.addressCity)
            TextField(L.t("contractor.contact"), text: $value.contact).textInputAutocapitalization(.never)
            Button(L.t("contractor.contacts")) { contacts = true }.accessibilityIdentifier("contractor-import-contact")
        } onDelete: {
            guard model.canEditHome(value.homeID) else { throw HomeError.readOnly }
            try model.mutate { $0.contractors?.removeAll { $0.id == value.id && $0.homeID == value.homeID } }
        }
        .sheet(isPresented: $contacts) {
            LocalContactPicker { contact in
                contacts = false
                guard let contact else { return }
                let given = contact.isKeyAvailable(CNContactGivenNameKey) ? contact.givenName : ""
                let family = contact.isKeyAvailable(CNContactFamilyNameKey) ? contact.familyName : ""
                let organization = contact.isKeyAvailable(CNContactOrganizationNameKey) ? contact.organizationName : ""
                let phone = contact.isKeyAvailable(CNContactPhoneNumbersKey) ? contact.phoneNumbers.first?.value.stringValue : nil
                let email = contact.isKeyAvailable(CNContactEmailAddressesKey) ? contact.emailAddresses.first.map { $0.value as String } : nil
                let city = contact.isKeyAvailable(CNContactPostalAddressesKey) ? contact.postalAddresses.first?.value.city : nil
                let person = [given, family].filter { !$0.isEmpty }.joined(separator: " ")
                if !organization.isEmpty || !person.isEmpty { value.name = organization.isEmpty ? person : organization }
                if let address = phone ?? email { value.contact = address }
                if let city, !city.isEmpty { value.area = city }
            }
        }
    }

    private func save() throws {
        guard model.canEditHome(value.homeID), value.valid else { throw HomeError.invalid }
        try model.mutate {
            var records = $0.contractors ?? []
            records.removeAll { $0.id == value.id }
            records.append(value)
            $0.contractors = records
        }
    }
}

private struct QuoteEditor: View {
    @EnvironmentObject private var model: HomeModel
    @State var value: ServiceQuote
    @State private var price: String = ""

    init(value: ServiceQuote) { _value = State(initialValue: value) }

    private var amount: Decimal? {
        let separator = NSRegularExpression.escapedPattern(for: Locale.current.decimalSeparator ?? ".")
        guard price.cleaned.range(of: "^[0-9]+(?:\(separator)[0-9]+)?$", options: .regularExpression) != nil else { return nil }
        return Decimal(string: price.cleaned, locale: .current)
    }

    var body: some View {
        LocalServiceEditor(title: L.t("quote.add"), canSave: value.valid && amount.map { $0 >= 0 } == true, onSave: save,
                           canDelete: (model.archive.quotes ?? []).contains { $0.id == value.id }) {
            TextField(L.t("contractor.request"), text: $value.request).accessibilityIdentifier("quote-request")
            TextField(L.t("contractor.name"), text: $value.provider).accessibilityIdentifier("quote-provider")
            TextField(L.t("quote.amount"), text: $price).keyboardType(.decimalPad).accessibilityIdentifier("quote-amount")
            Picker(L.t("currency"), selection: $value.currency) {
                ForEach(Set([value.currency]).union(CurrencyCodes).sorted(), id: \.self) { Text($0).tag($0) }
            }
            OptionalDay(title: L.t("quote.available"), value: $value.available, id: "quote-available")
            TextField(L.t("quote.terms"), text: $value.terms, axis: .vertical).lineLimit(2...8)
        } onDelete: {
            guard model.canEditHome(value.homeID) else { throw HomeError.readOnly }
            try model.mutate { $0.quotes?.removeAll { $0.id == value.id && $0.homeID == value.homeID } }
        }
        .onAppear {
            if let existing = model.archive.quotes?.first(where: { $0.id == value.id }) { price = existing.amount.formatted(.number.grouping(.never)) }
        }
    }

    private func save() throws {
        guard model.canEditHome(value.homeID), let amount else { throw HomeError.invalid }
        var saved = value
        saved.amount = amount
        guard saved.valid else { throw HomeError.invalid }
        try model.mutate {
            var records = $0.quotes ?? []
            records.removeAll { $0.id == saved.id }
            records.append(saved)
            $0.quotes = records
        }
    }
}

private struct LocalServiceEditor<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?
    let title: String
    let canSave: Bool
    let onSave: () throws -> Void
    let canDelete: Bool
    @ViewBuilder let fields: () -> Fields
    let onDelete: () throws -> Void

    var body: some View {
        NavigationStack {
            Form {
                fields()
                if let issue { Text(issue).foregroundStyle(Palette.brick) }
                if canDelete {
                    Button(L.t("delete"), role: .destructive) { finish(onDelete) }
                }
            }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L.t("cancel")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L.t("save")) { finish(onSave) }.disabled(!canSave).accessibilityIdentifier("local-service-save")
                    }
                }
        }
    }

    private func finish(_ action: () throws -> Void) {
        do { try action(); dismiss() }
        catch { issue = (error as? HomeError)?.errorDescription ?? L.t("error.operation") }
    }
}

private struct LocalContactPicker: UIViewControllerRepresentable {
    let select: (CNContact?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(select: select) }
    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let controller = CNContactPickerViewController()
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: CNContactPickerViewController, context: Context) {}

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let select: (CNContact?) -> Void
        init(select: @escaping (CNContact?) -> Void) { self.select = select }
        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) { select(contact) }
        func contactPickerDidCancel(_ picker: CNContactPickerViewController) { select(nil) }
    }
}
