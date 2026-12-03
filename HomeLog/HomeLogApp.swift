import CloudKit
import StoreKit
import SwiftUI

@main
struct HomeLogApp: App {
    @UIApplicationDelegateAdaptor(HomeLogAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appDelegate.model)
                .environmentObject(appDelegate.model.purchases)
                .tint(Palette.green)
                .preferredColorScheme(.light)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: HomeModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.requestReview) private var requestReview

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1" }
    private var eligible: Bool { scene == .active && model.reviewReady(version: version) }

    var body: some View {
        Group {
            if model.loadingArchive {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure = model.startupFailure {
                    EmptyIllustration(title: failure, image: "emptyStartupDrive")
                    .frame(maxHeight: .infinity)
            } else {
                main
            }
        }
        .background(Palette.paper.ignoresSafeArea())
        .fullScreenCover(item: $model.panel, onDismiss: model.dismissed) { panel in
            panelView(panel)
                .environmentObject(model)
                .environmentObject(model.purchases)
                .tint(Palette.green)
                .background(Palette.paper.ignoresSafeArea())
        }
        .task { await model.start() }
        .task(id: scene) {
            model.cloudForeground = scene == .active
            if scene == .active {
                model.scheduleCloudSync()
                await model.refreshNotificationPermission()
            }
        }
        .task(id: eligible) {
            guard eligible else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, eligible, model.markReview(version: version) else { return }
            requestReview()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled && model.day != CivilDay() { model.refreshDay() }
            }
        }
        .onChange(of: scene) { _, phase in
            if phase == .active { model.refreshDay() }
            if phase != .inactive { model.nearby.refresh(active: phase == .active) }
        }
        .task(id: model.state.nearbyPairs?.map(\.id)) {
            model.nearby.refresh(active: scene != .background)
        }
        .onChange(of: model.tab) { _, _ in
            model.notice = nil
            model.returned()
        }
        .onChange(of: model.todayPath) { _, _ in model.returned() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in model.refreshDay() }
        .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in model.accountDidChange() }
    }

    private var main: some View {
        VStack(spacing: 0) {
            Group {
                switch model.tab {
                case .today:
                    NavigationStack(path: $model.todayPath) {
                        TodayView().navigationDestination(for: Destination.self, destination: destination)
                    }
                case .archive:
                    NavigationStack(path: $model.archivePath) {
                        ArchiveView().navigationDestination(for: Destination.self, destination: destination)
                    }
                case .log: NavigationStack { LogView() }
                }
            }
            .frame(maxHeight: .infinity)
            if let change = model.recentChange {
                HStack {
                    Label(L.t(change.entry == nil ? "skipped" : "completed"), systemImage: "checkmark.circle")
                    Spacer()
                    TextButton(title: L.t("undo"), id: "undo-completion", action: model.undo)
                }
                .padding(.horizontal, 16)
                .background(Palette.mist)
                .accessibilityElement(children: .contain)
            }
            if let notice = model.notice, model.panel == nil {
                InlineMessage(text: notice) { model.notice = nil }
            }
            if showTabs { tabs }
        }
        .background(Palette.paper.ignoresSafeArea())
    }

    private var showTabs: Bool {
        switch model.tab {
        case .today: model.todayPath.isEmpty
        case .archive: model.archivePath.isEmpty
        case .log: true
        }
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(HomeTab.allCases) { tab in
                Button { model.tab = tab } label: {
                    Label(tab.title, systemImage: tab.icon)
                        .labelStyle(VerticalLabelStyle(selected: model.tab == tab))
                        .font(.caption.weight(model.tab == tab ? .bold : .medium))
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(model.tab == tab ? Palette.green : Palette.muted)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("tab-" + tab.rawValue)
                .accessibilityAddTraits(model.tab == tab ? .isSelected : [])
            }
        }
        .background(.white)
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1).allowsHitTesting(false) }
        .background { Color.white.ignoresSafeArea(edges: .bottom) }
    }

    @ViewBuilder
    private func destination(_ route: Destination) -> some View {
        switch route {
        case .rooms: RoomList()
        case let .browse(kind): ItemList(title: kind.title, kind: kind)
        case .warranty: ItemList(title: L.t("warranty"), warrantyOnly: true)
        case .supplies: ItemList(title: L.t("supplies"), suppliesOnly: true)
        case .paint: PaintView()
        case let .device(id): DeviceView(id: id)
        case let .deviceLog(id): LogView(deviceID: id).homeBack()
        case .tasks: TasksView()
        case .renovations: RenovationList()
        case let .renovation(id): RenovationDetail(id: id)
        case .calendar: CareCalendarView()
        case .suggestions: CareSuggestionsView()
        case .fault: FaultGuideView()
        case .contractors: ContractorView()
        }
    }

    @ViewBuilder
    private func panelView(_ route: Panel) -> some View {
        switch route {
        case .paywall: Paywall()
        case .settings: SettingsView()
        case let .house(house): HouseEditor(house: house)
        case let .room(room): RoomEditor(room: room)
        case let .item(item): ItemEditor(item: item)
        case let .entry(entry): EntryEditor(entry: entry)
        case let .task(task): TaskEditor(task: task)
        case let .checklist(region): ChecklistView(initial: region)
        case .pdf: ExportView(feature: .pdf)
        case .spending: ExportView(feature: .spending)
        case let .attachments(id, isRecord): ExportView(feature: .attachments, subject: id, isRecord: isRecord)
        case let .card(milestone): CardShareView(milestone: milestone)
        case .sharing: CloudShareView()
        case .nearby: NearbySyncView(sync: model.nearby)
        case let .project(value): RenovationEditor(project: value)
        case let .projectTask(value): RenovationTaskEditor(task: value)
        case let .projectBudget(value): RenovationBudgetEditor(item: value)
        case let .projectMilestone(value): RenovationMilestoneEditor(milestone: value)
        case let .projectExpense(entry, budget, _): EntryEditor(entry: entry, budget: budget)
        case let .projectPDF(id): ExportView(feature: .pdf, renovation: id)
        }
    }
}

private struct VerticalLabelStyle: LabelStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 3) {
            configuration.icon.font(.system(size: 17))
                .frame(width: 46, height: 25)
                .background(selected ? Palette.mist : .clear, in: Capsule())
            configuration.title
        }
    }
}

struct TextButton: View {
    let title: String
    let id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 5).frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(Palette.green).accessibilityIdentifier(id)
    }
}

private struct BackButtonModifier: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let title: String

    func body(content: Content) -> some View {
        content.navigationBarBackButtonHidden()
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Label(title, systemImage: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("go-back")
                }
            }
    }
}

extension View {
    func homeBack(_ title: String = L.t("back")) -> some View {
        modifier(BackButtonModifier(title: title))
    }
}

struct InlineMessage: View {
    let text: String
    let close: () -> Void
    var body: some View {
        HStack(spacing: 7) {
            Text(text).font(.footnote).accessibilityIdentifier("inline-message")
            Spacer()
            IconButton(label: L.t("close"), icon: "xmark", id: "dismiss-message", action: close)
        }
        .padding(.horizontal, 12)
        .background(Palette.mist)
    }
}

struct EditorPage<Content: View>: View {
    @EnvironmentObject private var model: HomeModel
    let title: String
    var cancelTitle = L.t("close")
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let notice = model.notice { InlineMessage(text: notice) { model.notice = nil } }
                content().frame(maxHeight: .infinity)
            }
            .background(Palette.paper.ignoresSafeArea())
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    TextButton(title: cancelTitle, id: "close-panel") { model.notice = nil; model.panel = nil }
                }
            }
        }
    }
}

struct Paywall: View {
    @EnvironmentObject private var model: HomeModel
    @EnvironmentObject private var purchases: Purchases
    private var price: String { purchases.product?.displayPrice ?? Purchases.fallbackPrice }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L.t("app.name")).font(.subheadline.bold())
                Spacer()
                IconButton(label: L.t("close"), icon: "xmark", id: "paywall-close", action: close)
            }
            .padding(.horizontal, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    hero
                    VStack(spacing: 0) {
                        IconRow(title: L.t("pro.houses"), subtitle: L.t("pro.houses.note"), icon: "house", chevron: false)
                        Divider().padding(.leading, 62)
                        IconRow(title: L.t("feature.pdf"), subtitle: L.t("pro.pdf.note"), icon: "doc.text", color: Palette.blue, chevron: false)
                        Divider().padding(.leading, 62)
                        IconRow(title: L.t("pro.tasks"), subtitle: L.t("pro.tasks.note"), icon: "calendar", color: Palette.mustard, chevron: false)
                    }.padding(.vertical, 4).card()
                    SectionTitle(title: L.t("compare"))
                    comparison
                }.page()
            }
            .accessibilityIdentifier("paywall-scroll")
            footer
        }
        .foregroundStyle(Palette.ink)
        .background(Palette.paper.ignoresSafeArea())
        .task { await purchases.loadProduct() }
        .onChange(of: purchases.entitlement.hasPro) { _, unlocked in if unlocked { close() } }
    }

    private var hero: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 8) {
                Label(L.t("one-time"), systemImage: "key")
                    .font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Palette.mist, in: Capsule()).foregroundStyle(Palette.forest)
                Text(L.t("upgrade")).font(.title.bold()).foregroundStyle(.white)
                Text(L.t("pro.hero")).font(.caption).foregroundStyle(Palette.mist).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 2)
            ZStack {
                Image("proArchiveDocument").resizable().scaledToFit()
                    .frame(width: 50, height: 64)
                    .offset(x: 20, y: -17)
                    .accessibilityHidden(true)
                Image("proArchiveFolder").resizable().scaledToFit()
                    .frame(width: 78, height: 66)
                    .offset(x: -6, y: 13)
                    .accessibilityHidden(true)
                Image("proVerificationSeal").resizable().scaledToFit()
                    .frame(width: 30, height: 30)
                    .offset(x: 34, y: 33)
                    .accessibilityHidden(true)
            }
            .frame(width: 112, height: 108)
            .background { Circle().fill(Palette.mist).frame(width: 108, height: 108) }
        }
        .frame(minHeight: 133)
        .padding(16)
        .background(LinearGradient(colors: [Palette.forest, Color(rgb: 0x487A59)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private var comparison: some View {
        Grid(alignment: .leading, horizontalSpacing: 5, verticalSpacing: 2) {
            compareRow("", "free", "premium", header: true)
            compareRow("houses", "limit.one", "limit.multi")
            compareRow("archive.items", "limit.twelve", "unlimited")
            compareRow("enabled.tasks", "limit.six", "unlimited")
            compareRow("project.active", "limit.one", "limit.multi")
            compareRow("feature.pdf", "limit.sample", "unlimited")
            compareRow("feature.spending", "limit.sample", "unlimited")
            compareRow("feature.attachments", "limit.sample", "unlimited")
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .card(radius: 16)
    }

    private func compareRow(_ label: String, _ free: String, _ pro: String, header: Bool = false) -> some View {
        GridRow {
            Text(label.isEmpty ? "" : L.t(label)).frame(maxWidth: .infinity, alignment: .leading)
            Text(L.t(free)).foregroundStyle(Palette.muted).frame(minWidth: 60)
            Text(L.t(pro)).foregroundStyle(Palette.forest).frame(minWidth: 70, minHeight: 22)
                .background(Palette.mist, in: RoundedRectangle(cornerRadius: 5))
        }
        .font(.caption2.weight(header ? .bold : .regular))
    }

    private var footer: some View {
        VStack(spacing: 4) {
            if let message = purchases.message {
                Text(message).font(.caption).foregroundStyle(Palette.muted).accessibilityIdentifier("purchase-message")
            }
            ActionButton(title: purchases.entitlement.hasPro ? L.t("premium.active") : L.f("buy.price", price),
                         icon: "key", id: "buy-pro") { Task { await purchases.buy() } }
                .disabled(purchases.busy || purchases.entitlement.hasPro)
            Text(L.t("no.ads")).font(.caption2).foregroundStyle(Palette.muted)
            ActionButton(title: L.t("continue.free"), icon: "arrow.right", id: "continue-free", primary: false, action: close)
            TextButton(title: L.t("restore.purchases"), id: "restore-purchases") { Task { await purchases.restore() } }
                .disabled(purchases.busy)
        }
        .padding(.horizontal, 20).padding(.top, 9)
        .background(Palette.paper)
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1).allowsHitTesting(false) }
        .background { Palette.paper.ignoresSafeArea(edges: .bottom) }
    }

    private func close() { model.panel = nil }
}
