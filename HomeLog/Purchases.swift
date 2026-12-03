import Combine
import Foundation
import StoreKit

@MainActor
final class Purchases: ObservableObject {
    static let fallbackPrice = "US$3.99"
    static let proID = Bundle.main.object(forInfoDictionaryKey: "HomeLogProProductID") as? String
        ?? "com.hgsldswk.homelog.pro"
    @Published private(set) var entitlement = Entitlement()
    @Published private(set) var product: Product?
    @Published private(set) var busy = false
    @Published var message: String?
    private var listener: Task<Void, Never>?
    private var revision = 0
    private let testing = Launch.testing

    init(entitlement: Entitlement = Entitlement()) {
        self.entitlement = entitlement
        if Launch.testing && Launch.arguments.contains("-pro") { self.entitlement.purchasedPro = true }
    }

    deinit { listener?.cancel() }

    func start() async {
        guard !testing, !Launch.freePeriod else { return }
        if listener == nil {
            listener = Task { [weak self] in
                for await result in StoreKit.Transaction.updates {
                    guard !Task.isCancelled else { return }
                    if case .verified(let transaction) = result, transaction.productID == Self.proID {
                        await self?.apply(transaction)
                    }
                }
            }
        }
        await refresh()
    }

    private func refresh() async {
        revision += 1
        let stamp = revision
        var hasPro = false
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == Self.proID,
               transaction.productType == .nonConsumable, transaction.revocationDate == nil,
               !transaction.isUpgraded { hasPro = true }
        }
        if revision == stamp { entitlement.purchasedPro = hasPro }
    }

    func loadProduct() async {
        guard !testing, product == nil, !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            product = try await Product.products(for: [Self.proID]).first { $0.type == .nonConsumable }
            if product == nil { message = L.t("purchase.catalog") }
        } catch { message = L.t("purchase.catalog") }
    }

    func buy() async {
        guard !busy, let product else {
            await loadProduct()
            return
        }
        busy = true
        message = nil
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)): await apply(transaction)
            case .success(.unverified): message = L.t("purchase.verify")
            case .pending: message = L.t("purchase.pending")
            case .userCancelled: break
            @unknown default: message = L.t("purchase.verify")
            }
        } catch { message = L.t("purchase.failed") }
    }

    func restore() async {
        guard !busy, !testing else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh()
            message = L.t(entitlement.hasPro ? "purchase.restored" : "purchase.none")
        } catch { message = L.t("purchase.restoreFailed") }
    }

    private func apply(_ transaction: StoreKit.Transaction) async {
        guard transaction.productID == Self.proID, transaction.productType == .nonConsumable else { return }
        revision += 1
        entitlement.purchasedPro = transaction.revocationDate == nil && !transaction.isUpgraded
        await transaction.finish()
    }
}
