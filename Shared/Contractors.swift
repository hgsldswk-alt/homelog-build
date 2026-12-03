import Foundation

struct LocalContractor: Codable, Equatable, Identifiable {
    var id = UUID()
    var homeID: UUID
    var name = ""
    var service: HomeService = .general
    var area = ""
    var contact = ""

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 160 && area.count <= 160 && contact.count <= 200
    }

    static func matches(home: UUID, service: HomeService?, area: String, archive: Archive) -> [Self] {
        let stored = (archive.contractors ?? []).filter { $0.homeID == home }
        let history = archive.log.filter { $0.homeID == home && !$0.vendor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { ($0.day, $0.id.uuidString) > ($1.day, $1.id.uuidString) }
        let grouped = Dictionary(grouping: history, by: { identity($0.vendor) })
        let query = area.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = stored.filter { contractor in
            (service == nil || service == contractor.service) && (query.isEmpty || contractor.area.localizedCaseInsensitiveContains(query))
        }
        let inferred = grouped.compactMap { key, entries -> Self? in
            guard query.isEmpty, let first = entries.first, !stored.contains(where: { identity($0.name) == key }) else { return nil }
            let categories = HomeService.allCases.filter { trade in entries.contains { trade.matches($0.title + " " + $0.notes) } }
            if let service, !categories.contains(service) && !(service == .general && categories.isEmpty) { return nil }
            return Self(id: StableID.make("local-contractor/\(home)/\(key)"), homeID: home, name: first.vendor,
                        service: service ?? categories.first ?? .general,
                        contact: entries.compactMap(\.vendorContact).first { !$0.isEmpty } ?? "")
        }
        return (known + inferred).sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
    }

    static func identity(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }
}

struct ServiceQuote: Codable, Equatable, Identifiable {
    var id = UUID()
    var homeID: UUID
    var request = ""
    var provider = ""
    var amount: Decimal = 0
    var currency = Locale.current.currency?.identifier ?? "USD"
    var available: CivilDay?
    var terms = ""

    var valid: Bool {
        !LocalContractor.identity(request).isEmpty && !LocalContractor.identity(provider).isEmpty &&
        request.count <= 500 && provider.count <= 160 && terms.count <= 2_000 &&
        !amount.isNaN && amount >= 0 && amount <= Decimal(1_000_000_000_000 as Int64) &&
        CurrencyCodes.contains(currency)
    }

    struct Comparison: Identifiable {
        let request: String
        let currency: String
        let quotes: [ServiceQuote]
        var id: String { currency + "/" + LocalContractor.identity(request) }
    }

    static func compare(_ quotes: [Self], home: UUID) -> [Comparison] {
        struct Group: Hashable { let request: String; let currency: String }
        return Dictionary(grouping: quotes.filter { $0.homeID == home && $0.valid }) {
            Group(request: LocalContractor.identity($0.request), currency: $0.currency)
        }.map { key, quotes in
            let sorted = quotes.sorted { ($0.amount, $0.available ?? CivilDay.distantFuture, $0.id.uuidString) <
                ($1.amount, $1.available ?? CivilDay.distantFuture, $1.id.uuidString) }
            return Comparison(request: sorted[0].request, currency: key.currency, quotes: sorted)
        }.sorted { ($0.request, $0.currency) < ($1.request, $1.currency) }
    }
}

private extension CivilDay {
    static let distantFuture = CivilDay(year: 9999, month: 12, day: 31)!
}
