import SwiftUI
import UIKit

struct NearbySyncView: View {
    @EnvironmentObject private var model: HomeModel
    @ObservedObject var sync: NearbySync
    @State private var code = ""
    @State private var removal: UUID?
    @State private var resolution: UUID?

    var body: some View {
        EditorPage(title: L.t("nearby.title")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    IconRow(title: L.t("nearby.title"), subtitle: L.t("nearby.scope"),
                            icon: "iphone.gen3.radiowaves.left.and.right", color: Palette.blue, chevron: false).card()
                    if model.canSyncNearby(model.house.id),
                       model.state.nearbyPairs?.contains(where: { $0.homeID == model.house.id }) != true {
                        ActionButton(title: L.f("nearby.start", model.house.name), icon: "link", id: "nearby-start") {
                            perform { _ = try model.startNearbyPair() }
                        }
                    }
                    ForEach(model.state.nearbyPairs ?? []) { pair in pairedCard(pair) }
                    if model.state.nearbyPairs?.contains(where: { $0.homeID == nil }) != true { joinCard }
                }.page()
            }
        }
        .confirmationDialog(L.t("nearby.remove.note"), isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), titleVisibility: .visible) {
            if let removal {
                Button(L.t("nearby.remove"), role: .destructive) { perform { try model.removeNearbyPair(removal) } }
            }
        }
        .confirmationDialog(L.t("nearby.conflict.note"), isPresented: Binding(get: { resolution != nil }, set: { if !$0 { resolution = nil } }), titleVisibility: .visible) {
            if let resolution, let pair = model.state.nearbyPairs?.first(where: { $0.id == resolution }) {
                Button(L.t("nearby.keep.local")) { sync.retry(pair.id, preferGuest: !pair.isHost) }
                Button(L.t("nearby.keep.remote")) { sync.retry(pair.id, preferGuest: pair.isHost) }
            }
        }
    }

    private var joinCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: L.t("nearby.join"))
            TextField(L.t("nearby.code"), text: $code).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("nearby-code")
            ActionButton(title: L.t("nearby.join"), icon: "arrow.down.circle", id: "nearby-join", primary: false) {
                perform { _ = try model.joinNearbyPair(code); code = "" }
            }.disabled(code.cleaned.isEmpty)
        }.padding(14).card()
    }

    private func pairedCard(_ pair: NearbyPair) -> some View {
        let state = sync.statuses[pair.id] ?? .waiting
        let title = model.archive.houses.first { $0.id == pair.homeID }?.name ?? L.t("nearby.join")
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: title)
            StatusPill(title: L.t("nearby.status." + state.rawValue), color: state == .failed || state == .conflict ? Palette.brick : Palette.green)
                .accessibilityIdentifier("nearby-status-" + state.rawValue)
            if pair.isHost && pair.partner == nil {
                Text(pair.secret.uuidString).font(.footnote.monospaced()).textSelection(.enabled)
                ActionButton(title: L.t("nearby.copy"), icon: "doc.on.doc", id: "nearby-copy", primary: false) {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": pair.secret.uuidString]],
                                                 options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                    model.notify(L.t("nearby.copied"))
                }
                Text(L.t("nearby.code.note")).font(.footnote).foregroundStyle(Palette.muted)
            }
            if state == .conflict {
                ActionButton(title: L.t("nearby.review"), icon: "exclamationmark.arrow.triangle.2.circlepath", id: "nearby-review") {
                    resolution = pair.id
                }
            } else if state == .premium {
                ActionButton(title: L.t("upgrade"), icon: "key", id: "nearby-upgrade") { model.present(.paywall) }
            } else if state == .failed || state == .unavailable || (!pair.isHost && state == .waiting) {
                ActionButton(title: L.t("nearby.retry"), icon: "arrow.clockwise", id: "nearby-retry", primary: false) { sync.retry(pair.id) }
            }
            TextButton(title: L.t("nearby.remove"), id: "nearby-remove") { removal = pair.id }
        }.padding(14).card()
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() }
        catch {
            if let error = error as? NearbySyncError {
                model.notice = L.t(error == .invalid ? "nearby.invalid" : "nearby.status.unavailable")
            } else { model.show(error) }
        }
    }
}
