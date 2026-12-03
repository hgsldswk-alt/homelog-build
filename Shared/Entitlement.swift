import Foundation

enum PremiumFeature: String, Codable, CaseIterable, Identifiable {
    case pdf, spending, attachments
    var id: Self { self }
    var title: String { L.t("feature." + rawValue) }
}

enum PremiumAccess: Equatable { case unlocked, sample, locked }

struct Entitlement {
    static let freeHomes = 1
    static let freeItems = 12
    static let freeTasks = 6
    static let freeActiveProjects = 1

    var purchasedPro = false
    var hasPro: Bool { Launch.freePeriod || purchasedPro }

    func allowsAdding(_ count: Int = 1, to existing: Int, limit: Int) -> Bool {
        count == 0 || hasPro || (count > 0 && count <= limit - existing)
    }

    func access(_ feature: PremiumFeature, used: Set<PremiumFeature>) -> PremiumAccess {
        if hasPro { return .unlocked }
        return used.contains(feature) ? .locked : .sample
    }

    func generate<T>(_ feature: PremiumFeature, used: inout Set<PremiumFeature>,
                     confirmed: Bool, work: () throws -> T) throws -> T {
        let access = access(feature, used: used)
        guard access == .unlocked || (access == .sample && confirmed) else { throw HomeError.premium }
        let value = try work()
        if access == .sample { used.insert(feature) }
        return value
    }
}
