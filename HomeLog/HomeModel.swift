import CloudKit
import Combine
import Foundation

enum HomeTab: String, CaseIterable, Identifiable {
    case today, archive, log
    var id: Self { self }
    var title: String { L.t(rawValue) }
    var icon: String {
        switch self {
        case .today: "house"
        case .archive: "folder"
        case .log: "list.bullet.rectangle"
        }
    }
}

enum Destination: Hashable {
    case rooms, browse(ItemKind), warranty, supplies, paint, device(UUID), deviceLog(UUID), tasks
    case renovations, renovation(UUID), calendar, suggestions, fault, contractors
}

enum Panel: Identifiable {
    case paywall, settings, house(House?), room(Room?), item(ArchiveItem), entry(LogEntry), task(CareTask)
    case checklist(TemplateRegion?), pdf, spending, attachments(UUID, Bool), card(Bool)
    case sharing, nearby, project(RenovationProject), projectTask(RenovationTask), projectBudget(RenovationBudgetItem)
    case projectMilestone(RenovationMilestone)
    case projectExpense(LogEntry, RenovationBudgetItem, ShareEditBaseline?), projectPDF(UUID)

    var id: String {
        switch self {
        case .paywall: "paywall"
        case .settings: "settings"
        case .house: "house"
        case .room: "room"
        case .item: "item"
        case .entry: "entry"
        case .task: "task"
        case .checklist: "checklist"
        case .pdf: "pdf"
        case .spending: "spending"
        case .attachments: "attachments"
        case .card: "card"
        case .sharing: "sharing"
        case .nearby: "nearby"
        case .project: "project"
        case .projectTask: "projectTask"
        case .projectBudget: "projectBudget"
        case .projectMilestone: "projectMilestone"
        case .projectExpense: "projectExpense"
        case .projectPDF: "projectPDF"
        }
    }
}

@MainActor
final class HomeModel: ObservableObject {
    @Published private(set) var state: AppData
    @Published var tab: HomeTab = .today
    @Published var logFilter: RecordKind?
    @Published var todayPath: [Destination] = []
    @Published var archivePath: [Destination] = []
    @Published var panel: Panel? {
        didSet { editBaseline = panel.flatMap(makeEditBaseline) }
    }
    @Published var notice: String?
    @Published private(set) var recentChange: CareChange?
    @Published private(set) var startupFailure: String?
    @Published private(set) var loadingArchive = false
    @Published private(set) var notificationsDenied = false
    @Published var permissionInProgress = false
    @Published var didReturnHome = false
    @Published var day: CivilDay
    @Published var shareAccount: ShareAccount = .checking
    @Published var cloudBusy = false
    @Published var cloudFailure = false
    @Published var cloudIssueHomes: Set<UUID> = []
    @Published var cloudStorageFull = false
    var serviceEditorOpen = false
    lazy var nearby = NearbySync(model: self)

    lazy var cloud = CloudShareStore()
    var cloudAccountID: String?
    var cloudIdentityChanging = false
    var cloudNeedsSync = false
    var cloudSubscribed = false
    var cloudIdentityRevision = 0
    var cloudSyncTask: Task<Void, Never>?
    var cloudRetry = ShareRetry()
    var cloudRetryTask: Task<Void, Never>?
    var cloudForeground = false
    var startupInvitations: [CKShare.Metadata] = []
    private(set) var editBaseline: ShareEditBaseline?

    private var nextPanel: Panel?
    private var expiry: Task<Void, Never>?
    private var noticeExpiry: Task<Void, Never>?
    private let store: LocalStore?
    private var startupLoad: Task<AppData?, Error>?
    private var stateRevision = 0
    let purchases: Purchases
    private let reminders = Reminders()
    private var purchaseObservation: AnyCancellable?

    var archive: Archive { state.archive }
    var house: House {
        archive.houses.first { $0.id == state.selectedHome } ?? archive.houses[0]
    }
    var rooms: [Room] { archive.rooms.filter { $0.homeID == house.id } }
    var items: [ArchiveItem] { archive.items.filter { $0.homeID == house.id } }
    var tasks: [CareTask] { archive.tasks.filter { $0.homeID == house.id } }
    var due: [CareTask] { tasks.filter(\.enabled).sorted { ($0.due, $0.title, $0.id.uuidString) < ($1.due, $1.title, $1.id.uuidString) } }
    var warranties: [WarrantyDeadline] { WarrantyDeadline.upcoming(in: items, from: day) }
    var entitlement: Entitlement { purchases.entitlement }
    var share: ShareBinding? { state.shares?[house.id] }
    var shareRequiresOriginalAccount: Bool {
        guard shareAccount == .available, let share else { return false }
        return share.account != cloudAccountID && !Launch.testing
    }
    var canEdit: Bool { canEditHome(house.id) }
    var ownsHouse: Bool { share?.role != .viewer && share?.role != .editor }

    func canEditHome(_ id: UUID) -> Bool {
        guard let binding = state.shares?[id] else { return true }
        return binding.allowsEditing(verifiedAccount: cloudAccountID, identityChanging: cloudIdentityChanging,
                                     offlineFixture: store == nil)
    }

    init(initialState: AppData? = nil, purchases: Purchases? = nil, storage: LocalStore? = nil) {
        self.purchases = purchases ?? Purchases()
        let args = Launch.arguments
        let today = CivilDay()
        day = today
        var archive = Archive()
        archive.houses = [House(name: L.t("my.home"))]
        if Launch.testing {
            if args.contains("-seed") { archive = Seed.archive(today: today) }
            Seed.applyHomeState(to: &archive, arguments: args, today: today)
            if args.contains("-project-seed") { Seed.applyRenovation(to: &archive, today: today) }
        }
        var initial = AppData(archive: archive, selectedHome: archive.houses.first?.id)
        if Launch.testing, let home = initial.selectedHome,
           args.contains("-share-viewer") || args.contains("-share-editor") {
            initial.shares = [home: ShareBinding(homeID: home, owner: "test-owner", account: "test",
                                                 role: args.contains("-share-viewer") ? .viewer : .editor, published: true)]
        }
        if let initialState {
            store = storage
            state = initialState
        } else if Launch.testing {
            store = nil
            state = initial
        } else {
            let root = URL.applicationSupportDirectory.appendingPathComponent("HomeLog", isDirectory: true)
            let storage = LocalStore(directory: root)
            store = storage
            state = initial
            loadingArchive = true
            startupLoad = Task.detached(priority: .userInitiated) { try storage.load() }
        }
        purchaseObservation = self.purchases.$entitlement.dropFirst().sink { [weak self] value in
            guard let self else { return }
            self.syncReminders(pro: value.hasPro)
        }
    }

    func start() async {
        await loadArchive()
        if startupFailure == nil {
            let args = Launch.arguments
            if Launch.testing && args.contains("-paywall") { panel = .paywall }
            else if !args.contains("-skip-first-paywall"), !state.firstPaywallShown {
                do {
                    try update { $0.firstPaywallShown = true }
                    if !Launch.freePeriod && !entitlement.hasPro && !hasPendingInvitations && panel == nil { panel = .paywall }
                } catch { show(error) }
            }
            syncReminders()
        }
        await purchases.start()
    }

    func loadArchive() async {
        guard let load = startupLoad else { return }
        let result = await load.result
        guard startupLoad != nil else { return }
        startupLoad = nil
        switch result {
        case .success(let restored):
            if let restored { state = restored }
        case .failure:
            startupFailure = L.t("error.load")
        }
        loadingArchive = false
        let invitations = startupInvitations
        startupInvitations = []
        for invitation in invitations { stageInvitation(invitation) }
        if cloudNeedsSync { scheduleCloudSync() }
    }

    func refreshDay() {
        day = CivilDay()
        syncReminders()
    }

    func show(_ error: Error) {
        noticeExpiry?.cancel()
        notice = LocalStore.isOutOfSpace(error) ? L.t("share.storageFull")
            : (error as? HomeError)?.errorDescription ?? L.t("error.operation")
    }

    func notify(_ text: String) {
        noticeExpiry?.cancel()
        notice = text
        noticeExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, self?.notice == text { self?.notice = nil }
        }
    }

    func update(cloudMerge: Bool = false, completionID: UUID? = nil,
                _ change: (inout AppData) throws -> Void) throws {
        guard startupFailure == nil, !loadingArchive else { throw HomeError.invalid }
        var draft = state
        try change(&draft)
        let unavailable = (draft.shares ?? [:]).filter { $0.value.role != .owner || $0.value.deleteRequested == true }.keys
        let validPairHomes = Set(draft.archive.houses.map(\.id)).subtracting(unavailable)
        draft.nearbyPairs?.removeAll { pair in
            guard let id = pair.homeID else { return false }
            return !validPairHomes.contains(id)
        }
        var queued = false
        if !cloudMerge && draft.archive != state.archive {
            queued = try queueCloudChanges(in: &draft, completionID: completionID)
        }
        try store?.save(draft)
        state = draft
        stateRevision += 1
        if queued { scheduleCloudSync() }
    }

    func updateFromCloud(check: () throws -> Void, _ change: (inout AppData) throws -> Void) async throws -> Bool {
        guard startupFailure == nil, !loadingArchive else { throw HomeError.invalid }
        try check()
        let revision = stateRevision
        var draft = state
        try change(&draft)
        if let store {
            let candidate = draft
            let known = store.knownBlobs
            let writer = Task.detached(priority: .utility) { try store.prepare(candidate, known: known) }
            let prepared = try await withTaskCancellationHandler {
                try await writer.value
            } onCancel: { writer.cancel() }
            defer { prepared.discard() }
            try check()
            guard revision == stateRevision else { return false }
            try store.commit(prepared)
        }
        state = draft
        stateRevision += 1
        return true
    }

    func mutate(_ change: (inout Archive) throws -> Void) throws {
        try update { state in
            try change(&state.archive)
            try Self.prepare(&state.archive)
        }
        syncReminders()
    }

    @discardableResult
    func act(_ action: () throws -> Void) -> Bool {
        do { try action(); return true }
        catch HomeError.premium { present(.paywall) }
        catch { show(error) }
        return false
    }

    private static func prepare(_ archive: inout Archive) throws {
        let used = Set(archive.items.flatMap(\.media) + archive.log.flatMap(\.media))
        archive.media.removeAll { !used.contains($0.id) }
        try archive.validateLocalStorage()
    }

    func present(_ destination: Panel) {
        notice = nil
        if panel != nil {
            nextPanel = destination
            panel = nil
        } else {
            panel = destination
        }
    }

    func dismissed() {
        if let next = nextPanel {
            nextPanel = nil
            panel = next
        } else {
            returned()
        }
    }

    func presentProjectExpense(_ entry: LogEntry, budget: RenovationBudgetItem) {
        present(.projectExpense(entry, budget, editBaseline))
    }

    func returned() {
        didReturnHome = tab == .today && todayPath.isEmpty
    }

    func go(_ destination: Destination) {
        if tab == .today { todayPath.append(destination) }
        else {
            tab = .archive
            archivePath.append(destination)
        }
    }

    func openProject(_ id: UUID) {
        guard let project = archive.projects.first(where: { $0.id == id }) else { return }
        let fromLog = tab == .log
        if project.homeID != house.id && !act({ try select(project.homeID) }) { return }
        if fromLog {
            tab = .archive
            archivePath = [.renovation(id)]
        } else { go(.renovation(id)) }
    }

    func canAddItems(homeID: UUID? = nil) -> Bool {
        !isOwnedHome(homeID ?? house.id) ||
            entitlement.allowsAdding(to: archive.items.filter { isOwnedHome($0.homeID) }.count,
                                     limit: Entitlement.freeItems)
    }

    func canEnableTasks(_ count: Int, homeID: UUID) -> Bool {
        !isOwnedHome(homeID) ||
            entitlement.allowsAdding(count, to: archive.tasks.filter { $0.enabled && isOwnedHome($0.homeID) }.count,
                                     limit: Entitlement.freeTasks)
    }

    func newItem(_ kind: ItemKind) {
        guard canEdit else { show(HomeError.readOnly); return }
        guard canAddItems() else { present(.paywall); return }
        present(.item(ArchiveItem(homeID: house.id, kind: kind, name: "")))
    }

    func newHouse() {
        guard entitlement.allowsAdding(to: state.ownHomeCount, limit: Entitlement.freeHomes) else {
            present(.paywall)
            return
        }
        present(.house(nil))
    }

    func select(_ home: UUID) throws {
        guard archive.houses.contains(where: { $0.id == home }) else { throw HomeError.missing }
        try update { $0.selectedHome = home }
        todayPath = []
        archivePath = []
        clearCloudUndo()
    }

    func saveHouse(_ value: House) throws {
        guard isOwnedHome(value.id), canEditHome(value.id) else {
            throw HomeError.readOnly
        }
        if !archive.houses.contains(where: { $0.id == value.id }) {
            guard entitlement.allowsAdding(to: state.ownHomeCount, limit: Entitlement.freeHomes) else { throw HomeError.premium }
        }
        try update { state in
            if let index = state.archive.houses.firstIndex(where: { $0.id == value.id }) { state.archive.houses[index] = value }
            else { state.archive.houses.append(value) }
            state.selectedHome = value.id
        }
        todayPath = []
        archivePath = []
    }

    func saveRoom(_ value: Room) throws {
        try mutate { data in
            if let index = data.rooms.firstIndex(where: { $0.id == value.id }) { data.rooms[index] = value }
            else { data.rooms.append(value) }
        }
    }

    func saveItem(_ value: ArchiveItem, newMedia: [Media]) throws {
        guard canEditHome(value.homeID) else { throw HomeError.readOnly }
        if !archive.items.contains(where: { $0.id == value.id }) && !canAddItems(homeID: value.homeID) { throw HomeError.premium }
        try mutate { data in
            data.media += newMedia.filter { value.media.contains($0.id) }
            if let index = data.items.firstIndex(where: { $0.id == value.id }) {
                data.items[index] = value
            } else {
                data.items.append(value)
            }
            if value.archived {
                for index in data.tasks.indices where data.tasks[index].deviceID == value.id {
                    data.tasks[index].enabled = false
                    data.tasks[index].snoozeUntil = nil
                }
            }
        }
    }

    func deleteItem(_ id: UUID) throws {
        try mutate { data in
            data.items.removeAll { $0.id == id }
            for index in data.items.indices where data.items[index].deviceID == id { data.items[index].deviceID = nil }
            for index in data.tasks.indices where data.tasks[index].deviceID == id {
                data.tasks[index].deviceID = nil
                data.tasks[index].enabled = false
                data.tasks[index].snoozeUntil = nil
            }
            for index in data.log.indices where data.log[index].deviceID == id { data.log[index].deviceID = nil }
        }
    }

    func record(_ value: LogEntry, newMedia: [Media], budget: RenovationBudgetItem? = nil) throws {
        guard canEditHome(value.homeID) else { throw HomeError.readOnly }
        if let budget {
            let project = try projectForEditing(budget.projectID)
            let key = ShareValue.budget(budget).key
            if state.shares?[value.homeID]?.published != true, let baseline = editBaseline,
               baseline.homeID == value.homeID, baseline.keys.contains(key),
               archive.shareSnapshot(value.homeID)[key] != baseline.values[key] {
                throw HomeError.shareChanged
            }
            guard value.homeID == project.homeID, value.currency == project.currency, value.amount != nil,
                  !archive.projectBudget.contains(where: { $0.id != budget.id && $0.entryID == value.id }),
                  !archive.projectBudget.contains(where: { $0.id == budget.id && $0.projectID != budget.projectID })
            else { throw HomeError.invalid }
        }
        if let project = archive.project(for: value.id) {
            guard value.homeID == project.homeID, value.currency == project.currency, value.amount != nil else {
                throw HomeError.invalid
            }
        }
        let existing = archive.log.contains(where: { $0.id == value.id })
        let today = day
        try update { draft in
            draft.archive.media += newMedia.filter { value.media.contains($0.id) }
            if let index = draft.archive.log.firstIndex(where: { $0.id == value.id }) { draft.archive.log[index] = value }
            else { draft.archive.log.append(value) }
            if var budget {
                budget.entryID = value.id
                Self.upsert(budget, in: &draft.archive.projectBudget)
            }
            try Self.prepare(&draft.archive)
            if !existing { Self.recordUse(&draft, entryID: value.id, on: today) }
        }
        notify(L.t("saved"))
    }

    func saveTask(_ value: CareTask) throws {
        let existing = archive.tasks.first(where: { $0.id == value.id })
        guard canEditHome(value.homeID) else {
            guard var local = existing, local.homeID == value.homeID else { throw HomeError.readOnly }
            local.reminders = value.reminders
            local.leadDays = value.leadDays
            local.snoozeUntil = value.snoozeUntil
            guard local == value else { throw HomeError.readOnly }
            try mutate { data in
                guard let index = data.tasks.firstIndex(where: { $0.id == value.id }) else { throw HomeError.missing }
                data.tasks[index] = value
            }
            return
        }
        let activating = value.enabled && existing?.enabled != true
        if value.enabled, let id = value.deviceID, archive.items.contains(where: { $0.id == id && $0.archived }) {
            throw HomeError.invalid
        }
        guard canEnableTasks(activating ? 1 : 0, homeID: value.homeID) else { throw HomeError.premium }
        if value.leadDays.count > 1 && value.leadDays != existing?.leadDays && !entitlement.hasPro { throw HomeError.premium }
        try mutate { data in
            if let index = data.tasks.firstIndex(where: { $0.id == value.id }) { data.tasks[index] = value }
            else { data.tasks.append(value) }
        }
    }

    @discardableResult
    func complete(_ task: CareTask, on actualDay: CivilDay? = nil) -> Bool {
        act {
            guard canEditHome(task.homeID) else { throw HomeError.readOnly }
            var change: CareChange?
            let today = day
            try update(completionID: archive.completionID(for: task)) { draft in
                let action = try draft.archive.complete(task.id, occurrence: task.due, on: actualDay ?? today, today: today)
                change = action
                if let id = action.entry?.id { Self.recordUse(&draft, entryID: id, on: today) }
            }
            didReturnHome = false
            offerUndo(change)
            syncReminders()
        }
    }

    @discardableResult
    func skip(_ task: CareTask) -> Bool {
        act {
            guard canEditHome(task.homeID) else { throw HomeError.readOnly }
            var change: CareChange?
            try mutate { change = try $0.skip(task.id, occurrence: task.due, today: day) }
            offerUndo(change)
        }
    }

    @discardableResult
    func snoozeTomorrow(_ task: CareTask) -> Bool {
        let tomorrow = day.adding(.day, 1)
        let fire = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow.date) ?? tomorrow.date
        return snooze(task, until: fire)
    }

    private func snooze(_ task: CareTask, until date: Date) -> Bool {
        act {
            try mutate { data in
                guard let index = data.tasks.firstIndex(where: { $0.id == task.id && $0.due == task.due }) else {
                    throw HomeError.missing
                }
                data.tasks[index].snoozeUntil = date
            }
            notify(L.t("snoozed"))
        }
    }

    private func offerUndo(_ change: CareChange?) {
        expiry?.cancel()
        recentChange = change
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.recentChange = nil }
        }
    }

    func undo() {
        guard let change = recentChange else { return }
        act {
            try update {
                try $0.archive.undo(change)
                if let id = change.entry?.id { $0.reviewUse?[id] = nil }
            }
            syncReminders()
            recentChange = nil
        }
    }

    func clearCloudUndo() {
        expiry?.cancel()
        recentChange = nil
    }

    var cloudEnabled: Bool { store != nil && startupFailure == nil }

    private func makeEditBaseline(_ panel: Panel) -> ShareEditBaseline? {
        let keys: [String]
        var carried: ShareEditBaseline?
        switch panel {
        case .house(let value): keys = value.map { ["Home-" + $0.id.uuidString] } ?? []
        case .room(let value): keys = value.map { [ShareValue.room($0).key] } ?? []
        case .item(let value): keys = [ShareValue.item(value).key]
        case .entry(let value): keys = [ShareValue.log(value).key]
        case .task(let value): keys = [ShareValue.care(value).key]
        case .project(let value): keys = [ShareValue.project(value).key]
        case .projectTask(let value): keys = [ShareValue.task(value).key]
        case .projectBudget(let value): keys = [ShareValue.budget(value).key]
        case .projectMilestone(let value): keys = [ShareValue.milestone(value).key]
        case .projectExpense(let entry, let budget, let baseline):
            keys = [ShareValue.log(entry).key, ShareValue.budget(budget).key]
            carried = baseline
        default: return nil
        }
        guard !keys.isEmpty else { return nil }
        let homeID: UUID
        switch panel {
        case .entry(let entry), .projectExpense(let entry, _, _): homeID = entry.homeID
        default: homeID = house.id
        }
        var values = archive.shareSnapshot(homeID)
        if let carried, carried.homeID == homeID {
            for key in carried.keys { values[key] = carried.values[key] }
        }
        return ShareEditBaseline(homeID: homeID, keys: Set(keys), values: values)
    }

    func importTasks(_ templates: [TaskTemplate], start: CivilDay) throws -> Int {
        let additions = try TaskTemplate.additions(templates, archive: archive, homeID: house.id, start: start)
        guard canEdit else { throw HomeError.readOnly }
        guard canEnableTasks(additions.count, homeID: house.id) else { throw HomeError.premium }
        if !additions.isEmpty { try mutate { $0.tasks += additions } }
        return additions.count
    }

    func restore(_ backup: Archive, selectedHome: UUID? = nil) throws {
        try Backup.validate(backup)
        let copy = backup.detachedCopy(selectedHome: selectedHome)
        try update {
            try $0.archive.append(copy.archive)
            try Self.prepare(&$0.archive)
            $0.selectedHome = copy.selectedHome
        }
        todayPath = []
        archivePath = []
        recentChange = nil
        syncReminders()
    }

    func access(_ feature: PremiumFeature) -> PremiumAccess {
        entitlement.access(feature, used: state.sampled)
    }

    func feature(_ feature: PremiumFeature, panel: Panel) {
        present(access(feature) == .locked ? .paywall : panel)
    }

    func generate<T>(_ feature: PremiumFeature, confirmed: Bool, work: () throws -> T) throws -> T {
        if access(feature) == .unlocked { return try work() }
        let access = entitlement
        var used = state.sampled
        let output = try access.generate(feature, used: &used, confirmed: confirmed, work: work)
        try update { $0.sampled = used }
        return output
    }

    func setNotifications(_ enabled: Bool) async {
        guard !permissionInProgress else { return }
        permissionInProgress = true
        defer { permissionInProgress = false }
        do {
            let allowed = enabled ? try await reminders.authorize() : false
            try update { $0.notifications = allowed }
            if enabled && !allowed { notice = L.t("notifications.denied") }
            syncReminders()
        } catch { show(error) }
        await refreshNotificationPermission()
    }

    func refreshNotificationPermission() async {
        let denied = await reminders.isDenied()
        if !Task.isCancelled { notificationsDenied = denied }
    }

    func syncReminders(pro: Bool? = nil) {
        guard !loadingArchive, startupFailure == nil else { return }
        let tasks = archive.tasks.filter { task in
            if state.shares?[task.homeID]?.deleteRequested == true { return false }
            if state.deferredReminderTasks?[task.homeID]?.contains(task.id) == true { return false }
            guard let binding = state.shares?[task.homeID], binding.role != .owner else { return true }
            return !cloudIdentityChanging && (!cloudEnabled || cloudAccountID == binding.account)
                && state.sharedReminders?.contains(task.homeID) == true
        }
        let ownItems = archive.items.filter { isOwnedHome($0.homeID) && state.shares?[$0.homeID]?.deleteRequested != true }
        reminders.sync(tasks: tasks, warranties: WarrantyDeadline.upcoming(in: ownItems, from: day, days: Int.max),
                       enabled: state.notifications, pro: pro ?? entitlement.hasPro)
    }

    func clearSharedNotifications(for homes: [UUID]) {
        reminders.clearDelivered(for: homes)
    }

    func waitForReminders() async { await reminders.waitForWork() }

    private static func recordUse(_ state: inout AppData, entryID: UUID, on day: CivilDay) {
        if state.reviewUse == nil { state.reviewUse = [:] }
        state.reviewUse?[entryID] = day
    }

    func reviewReady(version: String) -> Bool {
        guard !Launch.testing, !loadingArchive, startupFailure == nil, didReturnHome, tab == .today,
              todayPath.isEmpty, panel == nil, nextPanel == nil, notice == nil, recentChange == nil,
              !permissionInProgress, state.reviewVersion != version else { return false }
        let log = archive.log.filter { $0.day <= day }
        let completed = log.filter { $0.kind == .maintenance && $0.taskID != nil }
        let useDays = Set(log.compactMap { state.reviewUse?[$0.id] })
        guard let first = log.map(\.day).min(), let last = log.map(\.day).max(),
              let firstUse = useDays.min(), let lastUse = useDays.max() else { return false }
        return completed.count >= 3 && first.days(until: last) >= 7
            && useDays.count >= 3 && firstUse.days(until: lastUse) >= 7
    }

    func markReview(version: String) -> Bool {
        do { try update { $0.reviewVersion = version }; return true }
        catch { return false }
    }
}
