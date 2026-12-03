import CloudKit
import Network
import SwiftUI
import UIKit

@MainActor
final class HomeLogCloudEvents {
    static let shared = HomeLogCloudEvents()
    private var pending: [CKShare.Metadata] = []
    private weak var model: HomeModel?
    private var network: NWPathMonitor?

    func connect(_ model: HomeModel) {
        self.model = model
        let staged = pending
        pending = []
        for invitation in staged { model.stageInvitation(invitation) }
        if network == nil && model.cloudEnabled {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor in self?.refresh() }
            }
            monitor.start(queue: DispatchQueue(label: "HomeLog.iCloudReachability"))
            network = monitor
        }
    }

    func receive(_ metadata: CKShare.Metadata) {
        if let model { model.stageInvitation(metadata) }
        else { pending.append(metadata) }
    }

    func refresh() { model?.scheduleCloudSync() }

}

final class HomeLogAppDelegate: UIResponder, UIApplicationDelegate {
    lazy var model = HomeModel()

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        HomeLogCloudEvents.shared.connect(model)
        if !Launch.testing { application.registerForRemoteNotifications() }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = HomeLogSceneDelegate.self
        return config
    }

    func application(_ application: UIApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        HomeLogCloudEvents.shared.receive(metadata)
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard CKNotification(fromRemoteNotificationDictionary: userInfo) != nil else { return .noData }
        return await fetchSharedChanges()
    }

    func application(_ application: UIApplication,
                     performFetchWithCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        Task { completionHandler(await self.fetchSharedChanges()) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("HomeLog APNs registration failed: %@", error.localizedDescription)
    }

    private func fetchSharedChanges() async -> UIBackgroundFetchResult {
        switch await model.syncForPush() {
        case .newData: return .newData
        case .noData: return .noData
        case .failed: return .failed
        }
    }
}

final class HomeLogSceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let metadata = options.cloudKitShareMetadata { HomeLogCloudEvents.shared.receive(metadata) }
    }

    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        HomeLogCloudEvents.shared.receive(metadata)
    }
}

struct CloudShareView: View {
    @EnvironmentObject private var model: HomeModel
    @State private var permission: ShareRole = .editor
    @State private var systemShare: OpenShare?
    @State private var preparing = false
    @State private var restoring: ShareBatch?

    var body: some View {
        EditorPage(title: L.t("share.family")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    if model.hasPendingInvitations {
                        Label(L.t("share.accepting"), systemImage: "link")
                            .accessibilityIdentifier("share-joining")
                    }
                    if model.cloudBusy || preparing {
                        ProgressView(L.t("share.syncing")).accessibilityIdentifier("share-syncing")
                    } else if model.shareAccount == .signedOut {
                        status("share.signIn", icon: "icloud.slash", id: "share-signed-out")
                    } else if model.shareAccount == .unavailable {
                        status("share.unavailable", icon: "icloud.slash", id: "share-unavailable")
                    }
                    if model.cloudIssueHomes.contains(model.house.id) || model.cloudFailure {
                        status(model.cloudStorageFull ? "share.storageFull" : "share.failed",
                               icon: "exclamationmark.icloud", id: "share-failed")
                    }
                    if model.share?.pending.isEmpty == false {
                        status("share.pending", icon: "arrow.triangle.2.circlepath", id: "share-pending")
                    }
                    if model.share?.deleteRequested == true {
                        status("share.delete.pending", icon: "trash", id: "share-delete-pending")
                    }
                    if model.shareRequiresOriginalAccount {
                        status("share.originalAccount", icon: "lock.icloud", id: "share-original-account")
                    } else if model.shareAccount == .available && model.share?.deleteRequested != true &&
                                model.share?.stopRequested != true { actions }
                    if model.share?.role == .editor || model.share?.role == .viewer {
                        VStack(alignment: .leading, spacing: 5) {
                            Toggle(L.t("share.reminders"), isOn: Binding(
                                get: { self.model.state.sharedReminders?.contains(self.model.house.id) == true },
                                set: { self.model.setSharedReminders($0) }
                            )).accessibilityIdentifier("share-reminders")
                            if !model.state.notifications {
                                Text(L.t("notifications.note")).font(.caption).foregroundStyle(Palette.muted)
                            }
                        }.padding(12).card()
                    }
                    if !model.cloudConflicts.isEmpty { conflicts }
                    if !model.cloudRecoveries.isEmpty { recoveries }
                    ActionButton(title: L.t("share.retry"), icon: "arrow.clockwise",
                                 id: "share-retry", primary: false, action: model.scheduleCloudSync)
                        .disabled(model.cloudBusy || preparing)
                }.page()
            }
        }
        .sheet(item: $systemShare, onDismiss: model.scheduleCloudSync) { item in
            SystemShareView(item: item, container: self.model.cloud.container) {
                self.model.scheduleCloudSync()
            } stopped: {
                self.model.stoppedSharing(item, binding: item.binding)
            } failed: {
                self.model.cloudFailure = true
            }
            .ignoresSafeArea()
        }
        .task {
            if Launch.testing {
                model.shareAccount = Launch.arguments.contains("-share-signed-out") ? .signedOut : .available
            } else { model.scheduleCloudSync() }
        }
        .onChange(of: model.shareAccount) { _, account in
            if account != .available { self.systemShare = nil }
        }
        .confirmationDialog(L.t("share.draft.restore"), isPresented: Binding(
            get: { restoring != nil }, set: { if !$0 { restoring = nil } }
        ), titleVisibility: .visible, presenting: restoring) { batch in
            Button(L.t("share.reapply")) { model.reapplyCloudDraft(batch, restoreMissing: true) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                if let role = model.share?.role { StatusPill(title: role.title) }
                Text(model.house.name).font(.title2.bold()).foregroundStyle(Palette.forest)
                Text(L.t("share.scope")).font(.subheadline).foregroundStyle(Palette.ink)
                Text(L.t("share.private")).font(.caption).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
            Image("heroHouse").resizable().scaledToFit().frame(width: 78, height: 92)
                .accessibilityHidden(true)
        }
        .padding(16)
        .background(LinearGradient(colors: [Palette.mist, .white], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 18))
        .accessibilityIdentifier("share-scope")
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.ownsHouse {
                Text(L.t("share.upload.note")).font(.caption).foregroundStyle(Palette.muted)
                Picker(L.t("share.permission"), selection: $permission) {
                    Text(ShareRole.editor.title).tag(ShareRole.editor)
                    Text(ShareRole.viewer.title).tag(ShareRole.viewer)
                }
                .pickerStyle(.segmented).accessibilityIdentifier("share-permission")
                ActionButton(title: L.t("share.invite"), icon: "person.badge.plus", id: "share-invite") {
                    open(permission)
                }.disabled(model.cloudBusy || preparing)
            }
            if model.share?.published == true {
                ActionButton(title: L.t(model.ownsHouse ? "share.manage" : "share.members"),
                             icon: "person.2", id: "share-manage", primary: false) { open(nil) }
                    .disabled(model.cloudBusy || preparing)
            }
        }
    }

    private var conflicts: some View {
        let latest = model.archive.shareSnapshot(model.house.id)
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: L.t("share.conflict"))
            Text(L.t("share.conflict.note")).font(.footnote).foregroundStyle(Palette.muted)
            ForEach(model.cloudConflicts) { batch in
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(batch.edits, id: \.key) { edit in
                        Text(L.t("share.latest") + " · " + (latest[edit.key]?.draftDetail ?? L.t("share.removed")))
                            .font(.caption).foregroundStyle(Palette.muted)
                        Text(L.t("share.draft") + " · " + (edit.after?.draftDetail ?? L.t("share.removed")))
                            .font(.subheadline.weight(.semibold))
                    }
                    HStack {
                        TextButton(title: L.t("share.reapply"), id: "share-reapply") {
                            if batch.restoresRecords(in: latest) { restoring = batch }
                            else { model.reapplyCloudDraft(batch) }
                        }
                            .disabled(!model.canEdit)
                        Spacer()
                        TextButton(title: L.t("share.discard"), id: "share-discard") { model.discardCloudDraft(batch.id) }
                    }
                    if batch.edits.contains(where: { $0.after != nil }) {
                        TextButton(title: L.t("share.recover.copy"), id: "share-draft-copy") {
                            model.saveCloudDraftLocally(batch)
                        }
                    }
                }.padding(12).card()
            }
        }.accessibilityIdentifier("share-conflicts")
    }

    private var recoveries: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: L.t("share.recovered"))
            ForEach(model.cloudRecoveries) { recovery in
                ForEach(recovery.drafts) { batch in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(recovery.house.name).font(.subheadline.bold())
                        ForEach(batch.edits, id: \.key) { edit in
                            Text(edit.after?.draftDetail ?? (L.t("share.removed") + " · " + (edit.before?.draftDetail ?? "")))
                                .font(.caption)
                        }
                        if batch.edits.contains(where: { $0.after != nil }) {
                            TextButton(title: L.t("share.recover.copy"), id: "share-recover-copy") {
                                model.recoverCloudDraft(batch, recovery: recovery)
                            }
                        }
                    }.padding(12).card()
                }
            }
        }
    }

    private func status(_ key: String, icon: String, id: String) -> some View {
        IconRow(title: L.t(key), icon: icon, color: Palette.mustard, chevron: false)
            .padding(.vertical, 5).card().accessibilityIdentifier(id)
    }

    private func open(_ invitation: ShareRole?) {
        preparing = true
        Task {
            self.systemShare = await self.model.openCloudController(invitation: invitation)
            self.preparing = false
        }
    }
}

private struct SystemShareView: UIViewControllerRepresentable {
    let item: OpenShare
    let container: CKContainer
    let changed: () -> Void
    let stopped: () -> Void
    let failed: () -> Void

    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: item.share, container: container)
        controller.delegate = context.coordinator
        switch item.invitation {
        case .editor: controller.availablePermissions = [.allowPrivate, .allowReadWrite]
        case .viewer: controller.availablePermissions = [.allowPrivate, .allowReadOnly]
        default: controller.availablePermissions = [.allowPrivate, .allowReadOnly, .allowReadWrite]
        }
        return controller
    }

    func updateUIViewController(_ controller: UICloudSharingController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        let parent: SystemShareView
        init(_ parent: SystemShareView) { self.parent = parent }

        func itemTitle(for csc: UICloudSharingController) -> String? { parent.item.title }
        func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) { parent.changed() }
        func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) { parent.stopped() }
        func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) {
            parent.failed()
        }
    }
}
