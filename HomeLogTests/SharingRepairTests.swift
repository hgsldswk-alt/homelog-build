import CloudKit
import XCTest
@testable import HomeLog

final class SharingRepairTests: XCTestCase {
    @MainActor
    func testGuestEditsLockUntilIdentityVerifiedAndSurviveDetachWithAttachments() throws {
        let home = House(name: "Guest home")
        let file = Media(name: "receipt.txt", bytes: Data([1, 2, 3]))
        var entry = LogEntry(homeID: home.id, title: "Receipt", media: [file.id])
        let base = Archive(houses: [home], log: [entry], media: [file])
        entry.notes = "Saved offline"
        let local = Archive(houses: [home], log: [entry], media: [file])
        let batch = ShareBatch.difference(base.shareSnapshot(home.id), local.shareSnapshot(home.id))
        var guest = binding(home, role: .editor)
        guest.pending = [batch]
        XCTAssertFalse(guest.allowsEditing(verifiedAccount: nil, identityChanging: false))
        XCTAssertFalse(guest.allowsEditing(verifiedAccount: "other", identityChanging: false))
        XCTAssertFalse(guest.allowsEditing(verifiedAccount: guest.account, identityChanging: true))
        XCTAssertTrue(guest.allowsEditing(verifiedAccount: guest.account, identityChanging: false))

        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var state = AppData(archive: local, selectedHome: home.id, shares: [home.id: guest], sharedReminders: [home.id])
        var withConflict = state
        withConflict.shares?[home.id]?.conflicts = [batch]
        let unverified = HomeModel(initialState: withConflict, storage: store)
        XCTAssertTrue(unverified.cloudConflicts.isEmpty)
        unverified.discardCloudDraft(batch.id)
        XCTAssertEqual(unverified.state.shares?[home.id]?.conflicts, [batch])
        HomeModel.detach(guest, in: &state)
        try store.save(state)
        let saved = try XCTUnwrap(store.load())
        XCTAssertNil(saved.shares?[home.id])
        XCTAssertFalse(saved.archive.houses.contains(home))
        XCTAssertTrue(saved.archive.media.isEmpty)
        XCTAssertFalse(saved.sharedReminders?.contains(home.id) == true)

        let model = HomeModel(initialState: saved)
        model.shareAccount = .available
        model.cloudAccountID = "other"
        XCTAssertTrue(model.cloudRecoveries.isEmpty)
        model.cloudAccountID = guest.account
        let recovery = try XCTUnwrap(model.cloudRecoveries.first)
        XCTAssertEqual(recovery.pendingIDs, [batch.id])
        let copy = try recovery.localCopy(of: XCTUnwrap(recovery.drafts.first))
        XCTAssertEqual(copy.log.first?.notes, "Saved offline")
        XCTAssertEqual(copy.media.first?.bytes, file.bytes)
        XCTAssertEqual(copy.log.first?.media, copy.media.map(\.id))
    }

    func testLargeProjectDeletionPublishesOneTombstoneAndRejectsConcurrentChildren() throws {
        let home = House(name: "Home")
        let project = RenovationProject(homeID: home.id, name: "Extension")
        let tasks = (0..<101).map { RenovationTask(projectID: project.id, title: "Task \($0)", order: $0) }
        let original = Archive(houses: [home], projects: [project], projectTasks: tasks)
        var deleted = original
        deleted.removeProject(project.id)
        let base = original.shareSnapshot(home.id)
        let after = deleted.shareSnapshot(home.id)
        let batch = ShareBatch.difference(base, after)
        let projectKey = ShareValue.project(project).key
        XCTAssertEqual(batch.edits.count, 102)
        let request = batch.cloudEdits(try XCTUnwrap(batch.unapplied(in: base)))
        XCTAssertEqual(request.map(\.key), [projectKey])
        try ShareRequest.validate(request)

        var latest = original
        latest.projectTasks[100].notes = "Edited on another device"
        var owner = binding(home, archive: latest)
        owner.pending = [batch]
        XCTAssertEqual(try owner.reconcile(), latest.shareSnapshot(home.id))
        XCTAssertEqual(owner.conflicts, [batch])
        XCTAssertEqual(owner.serverValues.values.filter { $0.parentProjectID == project.id }.count, 101)
        latest = original
        latest.projectTasks.append(RenovationTask(projectID: project.id, title: "New child", order: 101))
        XCTAssertNil(batch.unapplied(in: latest.shareSnapshot(home.id)))

        owner = binding(home, archive: original)
        owner.pending = [batch]
        owner.server[projectKey] = ShareServerRecord(value: nil, fields: Data(), changeTag: "v2")
        let restarted = try JSONDecoder().decode(ShareBinding.self, from: JSONEncoder().encode(owner))
        owner = restarted
        XCTAssertEqual(try owner.reconcile(), after)
        XCTAssertTrue(owner.pending.isEmpty)
        XCTAssertEqual(owner.retiredProjectChildren.count, 101)
        let cleanup = try ShareRequest.prefix(owner.retiredProjectChildren, reserveFence: true)
        XCTAssertEqual(cleanup.count, ShareRequest.maxRecords - 1)
        for edit in cleanup { owner.server[edit.key] = ShareServerRecord(value: nil, fields: Data(), changeTag: "v3") }
        XCTAssertEqual(owner.serverValues, after)
        XCTAssertEqual(owner.retiredProjectChildren.count, 2)
    }

    func testAcceptedInviteSurvivesFailedImportAndSelectsHomeOnlyAfterCommit() throws {
        let local = House(name: "Local")
        let guest = House(name: "Shared")
        let accepted = binding(guest, role: .editor)
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let received = InviteProgress(metadata: Data([1]), account: nil)
        var state = AppData(archive: Archive(houses: [local]), selectedHome: local.id, invitations: ["invite": received])
        try store.save(state)
        XCTAssertNil(try store.load()?.invitations?["invite"]?.accepted)
        state.invitations?["invite"]?.account = accepted.account
        state.invitations?["invite"]?.accepted = accepted
        try store.save(state)

        var restarted = try XCTUnwrap(store.load())
        XCTAssertThrowsError(try restarted.importInvitation("invite", binding: accepted, snapshot: [:]))
        XCTAssertEqual(restarted.invitations?["invite"]?.accepted, accepted)
        XCTAssertEqual(restarted.selectedHome, local.id)
        XCTAssertNil(restarted.shares?[guest.id])
        try restarted.importInvitation("invite", binding: accepted, snapshot: accepted.serverValues)
        try store.save(restarted)
        var saved = try XCTUnwrap(store.load())
        XCTAssertNil(saved.invitations?["invite"])
        XCTAssertEqual(saved.selectedHome, guest.id)
        try saved.importInvitation("duplicate", binding: accepted, snapshot: nil)
        XCTAssertEqual(saved.archive.houses.filter { $0.id == guest.id }.count, 1)
    }

    func testPublicationResumesFromDurableBaseAndKeepsIndependentServerChanges() throws {
        let home = House(name: "Home")
        let kitchen = Room(homeID: home.id, name: "Kitchen")
        let original = Archive(houses: [home], rooms: [kitchen])
        let base = original.shareSnapshot(home.id)
        var local = original
        local.houses[0].name = "Renamed during publish"
        let draft = ShareBatch.difference(base, local.shareSnapshot(home.id))
        var intent = binding(home)
        intent.published = false
        intent.publicationBase = base
        intent.publicationStaged = true
        intent.pending = [draft]
        let persisted = try JSONDecoder().decode(ShareBinding.self, from: JSONEncoder().encode(intent))

        var server = original
        server.rooms[0].name = "Renamed elsewhere"
        var recovered = binding(home, archive: server)
        let projected = try recovered.finishPublication(from: persisted, local: local.shareSnapshot(home.id))
        let merged = try Archive.sharedFragment(projected, homeID: home.id)
        XCTAssertEqual(merged.houses.first?.name, "Renamed during publish")
        XCTAssertEqual(merged.rooms.first?.name, "Renamed elsewhere")
        XCTAssertTrue(recovered.published)
        XCTAssertNil(recovered.publicationBase)
        XCTAssertEqual(recovered.pending, [draft])
        XCTAssertTrue(recovered.conflicts.isEmpty)

        server.houses[0].name = "Competing name"
        recovered = binding(home, archive: server)
        XCTAssertEqual(try recovered.finishPublication(from: intent, local: local.shareSnapshot(home.id)),
                       server.shareSnapshot(home.id))
        XCTAssertEqual(recovered.conflicts, [draft])

        var legacy = intent
        legacy.publicationStaged = nil
        legacy.publicationBase = local.shareSnapshot(home.id)
        legacy.pending = []
        let serverOnlyRoom = Room(homeID: home.id, name: "Server-only room")
        server.rooms.append(serverOnlyRoom)
        recovered = binding(home, archive: server)
        XCTAssertEqual(try recovered.finishPublication(from: legacy, local: local.shareSnapshot(home.id)),
                       server.shareSnapshot(home.id))
        let legacyKeys = try XCTUnwrap(recovered.conflicts.first).edits.map(\.key)
        XCTAssertTrue(legacyKeys.contains("Home-" + home.id.uuidString))
        XCTAssertFalse(legacyKeys.contains(ShareValue.room(serverOnlyRoom).key))
    }

    @MainActor
    func testExpenseEditorKeepsOriginalBudgetBaselineAcrossSheetAndDeletion() throws {
        let home = House(name: "Home")
        let project = RenovationProject(homeID: home.id, name: "Kitchen", currency: "USD")
        let budget = RenovationBudgetItem(projectID: project.id, category: "Tiles", estimate: 80)
        let data = Archive(houses: [home], projects: [project], projectBudget: [budget])
        let expense = LogEntry(homeID: home.id, kind: .expense, title: "Tiles", amount: 50, currency: "USD")
        for removed in [false, true] {
            let model = HomeModel(initialState: AppData(archive: data, selectedHome: home.id,
                                                        shares: [home.id: binding(home, archive: data)]))
            model.present(.projectBudget(budget))
            try model.update(cloudMerge: true) {
                if removed { $0.archive.projectBudget = [] }
                else { $0.archive.projectBudget[0].notes = "Another member's note" }
            }
            model.presentProjectExpense(expense, budget: budget)
            model.dismissed()
            XCTAssertEqual(model.editBaseline?.values[ShareValue.budget(budget).key], .budget(budget))
            XCTAssertThrowsError(try model.record(expense, newMedia: [], budget: budget)) {
                XCTAssertEqual($0 as? HomeError, .shareConflict)
            }
            XCTAssertTrue(model.archive.log.isEmpty)
            XCTAssertEqual(model.archive.projectBudget.first?.notes, removed ? nil : "Another member's note")
            XCTAssertEqual(model.cloudConflicts.count, 1)
        }
    }

    func testDraftRetainsDeletedProjectExpenseAndMediaForConfirmedRestore() throws {
        let home = House(name: "Home")
        let project = RenovationProject(homeID: home.id, name: "Kitchen", currency: "USD")
        let file = Media(name: "receipt", bytes: Data([7, 8]))
        let entry = LogEntry(homeID: home.id, title: "Invoice", amount: 23, currency: "USD", media: [file.id])
        var item = RenovationBudgetItem(projectID: project.id, category: "Tile", entryID: entry.id)
        let original = Archive(houses: [home], log: [entry], media: [file], projects: [project], projectBudget: [item])
        var edited = original
        item.notes = "Edited while offline"
        edited.projectBudget = [item]
        let batch = ShareBatch.difference(original.shareSnapshot(home.id), edited.shareSnapshot(home.id))
        var owner = binding(home)
        owner.pending = [batch]
        var snapshot = try owner.reconcile()
        let draft = try XCTUnwrap(owner.conflicts.first)
        XCTAssertTrue(draft.restoresRecords(in: snapshot))
        XCTAssertEqual(draft.missingDependencies(in: snapshot), [
            ShareValue.project(project).key: .project(project), ShareValue.log(entry).key: .log(entry),
            ShareValue.media(file).key: .media(file)
        ])
        snapshot.merge(draft.missingDependencies(in: snapshot)) { current, _ in current }
        draft.apply(to: &snapshot)
        let restored = try Archive.sharedFragment(snapshot, homeID: home.id)
        XCTAssertEqual(restored.projectBudget, [item])
        XCTAssertEqual(restored.log, [entry])
        XCTAssertEqual(restored.media, [file])
    }

    @MainActor
    func testOwnerDeletionIntentSurvivesRestartUntilCloudConfirmation() throws {
        let home = House(name: "Owner's home")
        let guest = House(name: "Guest home")
        let file = Media(name: "file", bytes: Data([1]))
        let entry = LogEntry(homeID: home.id, title: "Draft", media: [file.id])
        let archive = Archive(houses: [home, guest], log: [entry], media: [file])
        let owner = binding(home, archive: archive)
        let visitor = binding(guest, role: .viewer)
        var state = AppData(archive: archive, selectedHome: home.id, shares: [home.id: owner, guest.id: visitor],
                            sharedReminders: [home.id, guest.id])
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let model = HomeModel(initialState: state, storage: store)
        XCTAssertThrowsError(try model.requestHomeDeletion(guest.id))
        try model.requestHomeDeletion(home.id)
        state = try XCTUnwrap(store.load())
        XCTAssertTrue(state.shares?[home.id]?.deleteRequested == true)
        XCTAssertFalse(model.canEditHome(home.id))
        XCTAssertTrue(state.archive.houses.contains(home))
        XCTAssertEqual(state.archive.media, [file])

        var stoppedOnly = state
        HomeModel.detach(owner, in: &stoppedOnly)
        XCTAssertEqual(stoppedOnly.archive, archive)
        XCTAssertNil(stoppedOnly.shares?[home.id])
        HomeModel.removeLocalHome(home.id, in: &state)
        XCTAssertEqual(state.archive.houses, [guest])
        XCTAssertEqual(state.selectedHome, guest.id)
        XCTAssertNil(state.shares?[home.id])
        XCTAssertTrue(state.archive.media.isEmpty)
        XCTAssertEqual(state.sharedReminders, [guest.id])
    }

    func testLocalStoreDeduplicatesAttachmentsAndLoadsTwoValidLargeHomes() throws {
        let home = House(name: "Local")
        let other = House(name: "Shared")
        let bytes = Data(repeating: 1, count: Backup.mediaLimit)
        let files = (0..<10).map { Media(name: "Receipt \($0)", bytes: bytes) }
        let localLog = LogEntry(homeID: home.id, title: "Receipts", media: files.prefix(5).map(\.id))
        let sharedLog = LogEntry(homeID: other.id, title: "Receipts", media: files.suffix(5).map(\.id))
        var local = Archive(houses: [home], log: [localLog], media: Array(files.prefix(5)))
        let remote = Archive(houses: [other], log: [sharedLog], media: Array(files.suffix(5)))
        let server = binding(other, role: .viewer, archive: remote)
        try local.replaceSharedHome(other.id, with: server.serverValues)
        XCTAssertNoThrow(try local.validateLocalStorage())
        XCTAssertThrowsError(try Backup.validate(local)) { XCTAssertEqual($0 as? HomeError, .tooLarge) }

        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try store.save(AppData(archive: local, shares: [other.id: server]))
        let blobs = store.directory.appendingPathComponent("attachments", isDirectory: true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: blobs.path).count, 1)
        let file = store.directory.appendingPathComponent("homelog.json")
        XCTAssertLessThan(try Data(contentsOf: file).count, 40_000)
        let restarted = try XCTUnwrap(LocalStore(directory: store.directory).load())
        XCTAssertEqual(restarted.archive, local)
        XCTAssertEqual(restarted.shares?[other.id], server)
        XCTAssertTrue(LocalStore.isOutOfSpace(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertFalse(LocalStore.isOutOfSpace(CocoaError(.fileReadNoSuchFile)))
    }

    @MainActor
    func testCloudSaveWithStaleRevisionKeepsNewerLocalEditAndOldToken() async throws {
        let home = House(name: "Home")
        let archive = Archive(houses: [home])
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var owner = binding(home)
        owner.token = Data([1])
        let initial = AppData(archive: archive, shares: [home.id: owner])
        try store.save(initial)
        let model = HomeModel(initialState: initial, storage: store)
        var checkpoints = 0
        let committed = try await model.updateFromCloud(check: {
            checkpoints += 1
            if checkpoints == 2 { try model.update(cloudMerge: true) { $0.archive.houses[0].name = "New local edit" } }
        }) {
            $0.shares?[home.id]?.token = Data([2])
        }
        XCTAssertFalse(committed)
        let saved = try XCTUnwrap(store.load())
        XCTAssertEqual(saved.archive.houses.first?.name, "New local edit")
        XCTAssertEqual(saved.shares?[home.id]?.token, Data([1]))
    }

    func testMissingStagedAttachmentLeavesLastCommittedArchiveAndTokenReadable() throws {
        let home = House(name: "Home")
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var owner = binding(home)
        owner.token = Data([1])
        var draft = AppData(archive: Archive(houses: [home]), shares: [home.id: owner])
        try store.save(draft)
        let attachment = Media(name: "Receipt", bytes: Data([1, 2, 3]))
        draft.archive.log = [LogEntry(homeID: home.id, title: "Invoice", media: [attachment.id])]
        draft.archive.media = [attachment]
        draft.shares?[home.id]?.token = Data([2])
        let pending = try store.prepare(draft, known: store.knownBlobs)
        defer { pending.discard() }
        let blob = try XCTUnwrap(pending.used.first)
        try FileManager.default.removeItem(at: pending.folder.appendingPathComponent(blob))
        XCTAssertThrowsError(try store.commit(pending))
        let saved = try XCTUnwrap(LocalStore(directory: store.directory).load())
        XCTAssertTrue(saved.archive.log.isEmpty)
        XCTAssertEqual(saved.shares?[home.id]?.token, Data([1]))
    }

    @MainActor
    func testOversizeUTF8EditsAreRejectedAndQuarantinedWorkDoesNotBlockTheQueue() throws {
        let home = House(name: "Home")
        let base = Archive(houses: [home])
        let snapshot = base.shareSnapshot(home.id)
        let huge = LogEntry(homeID: home.id, title: "Big note", notes: String(repeating: "房", count: 310_000))
        var changed = base
        changed.log = [huge]
        let large = ShareBatch.difference(snapshot, changed.shareSnapshot(home.id))
        XCTAssertThrowsError(try ShareRequest.validate(large.edits)) { XCTAssertEqual($0 as? HomeError, .shareTooLarge) }
        let model = HomeModel(initialState: AppData(archive: base, selectedHome: home.id, shares: [home.id: binding(home)]))
        XCTAssertThrowsError(try model.record(huge, newMedia: [])) { XCTAssertEqual($0 as? HomeError, .shareTooLarge) }
        XCTAssertTrue(model.archive.log.isEmpty)

        let nearLimit = (0..<3).map { _ in
            ShareValue.log(LogEntry(homeID: home.id, title: "Note", notes: String(repeating: "a", count: 650_000)))
        }
        let request = nearLimit.map { ShareEdit(key: $0.key, before: nil, after: $0) }
        for edit in request { XCTAssertNoThrow(try ShareRequest.validate([edit])) }
        XCTAssertThrowsError(try ShareRequest.validate(request))

        var owner = binding(home)
        changed.log = [LogEntry(homeID: home.id, title: "Independent edit")]
        let valid = ShareBatch.difference(snapshot, changed.shareSnapshot(home.id))
        owner.pending = [large, valid]
        owner.quarantine(large)
        owner.quarantine(large)
        XCTAssertEqual(try owner.reconcile(), changed.shareSnapshot(home.id))
        XCTAssertEqual(owner.pending, [valid])
        XCTAssertEqual(owner.conflicts, [large])
    }

    func testEarlyAndLegacyStuckCompletionCanAdvanceOnBothDevices() throws {
        let home = House(name: "Home")
        let due = CivilDay(year: 2027, month: 1, day: 2)!
        let early = CivilDay(year: 2026, month: 12, day: 2)!
        let task = CareTask(homeID: home.id, title: "Filter", cycle: Cycle(unit: .month, count: 1), due: due)
        var archive = Archive(houses: [home], tasks: [task])
        let completed = try archive.complete(task.id, occurrence: due, on: early, today: early)
        XCTAssertEqual(completed.after.due, due.adding(.month, 1))
        XCTAssertThrowsError(try archive.complete(task.id, occurrence: due, on: due, today: due))

        archive.tasks[0].due = due
        let before = archive.shareSnapshot(home.id)
        var second = archive
        let repaired = try archive.complete(task.id, occurrence: due, on: due, today: due)
        let other = try second.complete(task.id, occurrence: due, on: due.adding(.day, 1), today: due.adding(.day, 1))
        XCTAssertEqual(repaired.entry?.id, other.entry?.id)
        XCTAssertNotEqual(repaired.entry?.id, completed.entry?.id)
        XCTAssertEqual(archive.log.count, 2)
        let batch = ShareBatch.difference(before, second.shareSnapshot(home.id), completionID: other.entry?.id)
        XCTAssertEqual(batch.unapplied(in: archive.shareSnapshot(home.id)), [])
    }

    @MainActor
    func testSettingsPrivacyURLUsesSupportSitePrivacyAnchor() {
        XCTAssertEqual(SettingsView.privacyURL.absoluteString, "https://hgsldswk-alt.github.io/homelog-support/#privacy")
    }

    func testOfflineTemplateImportsShareTaskIdentityWithoutMergingManualTasks() throws {
        let home = House(name: "Home")
        let due = CivilDay(year: 2027, month: 1, day: 2)!
        let template = TaskTemplate(title: "Filter", cycle: Cycle(unit: .month, count: 1))
        let base = Archive(houses: [home])
        var first = base
        first.tasks = try TaskTemplate.additions([template], archive: base, homeID: home.id, start: due)
        var second = base
        second.tasks = try TaskTemplate.additions([template], archive: base, homeID: home.id, start: due)
        XCTAssertEqual(first.tasks, second.tasks)
        let importBatch = ShareBatch.difference(base.shareSnapshot(home.id), second.shareSnapshot(home.id))
        var server = binding(home, archive: first)
        server.pending = [importBatch]
        XCTAssertEqual(try server.reconcile(), first.shareSnapshot(home.id))
        XCTAssertTrue(server.pending.isEmpty && server.conflicts.isEmpty)
        let manual = CareTask(homeID: home.id, title: template.title, due: due)
        first.tasks.append(manual)
        XCTAssertEqual(first.shareSnapshot(home.id).values.filter { $0.kind == "Care" }.count, 2)
    }

    @MainActor
    func testBackgroundDeadlineReturnsOnceAndDeferredAssetsIdentifyStaleReminders() async {
        let completed = await SharePushCompletion.run(window: .seconds(1)) { .newData }
        XCTAssertEqual(completed, .newData)
        let timedOut = await SharePushCompletion.run(window: .zero) {
            try? await Task.sleep(for: .seconds(1))
            return .newData
        }
        XCTAssertEqual(timedOut, .failed)
        XCTAssertEqual(SharePushResult(changed: false, failed: false), .noData)
        XCTAssertEqual(SharePushResult(changed: true, failed: true), .failed)

        let home = House(name: "Home")
        let task = CareTask(homeID: home.id, title: "Filter")
        let before = binding(home, archive: Archive(houses: [home], tasks: [task])).server
        var moved = task
        moved.due = moved.due.adding(.month, 1)
        let after = binding(home, archive: Archive(houses: [home], tasks: [moved])).server
        XCTAssertEqual(ShareBinding.staleReminders(before: before, after: after), [task.id])
        XCTAssertEqual(ShareBinding.staleReminders(before: before, after: [:]), [task.id])
        XCTAssertTrue(ShareBinding.staleReminders(before: before, after: before).isEmpty)
    }

    func testTemporaryCloudFailuresRespectServerDelayAndBackoffIsPerQueue() {
        var retry = ShareRetry()
        let now = Date(timeIntervalSince1970: 1000)
        let home = ShareRetry.Key.home(UUID())
        let invite = ShareRetry.Key.invitation("invite")
        let limited = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 45])
        XCTAssertTrue(retry.failed(home, error: limited, now: now, jitter: 1))
        XCTAssertFalse(retry.ready(home, now: now.addingTimeInterval(44)))
        XCTAssertTrue(retry.ready(home, now: now.addingTimeInterval(45)))
        XCTAssertTrue(retry.failed(invite, error: ShareRetry.InvitationNotReady(), now: now, jitter: 1))
        XCTAssertEqual(retry.next(for: [home, invite]), now.addingTimeInterval(2))
        for _ in 0..<12 { XCTAssertTrue(retry.failed(invite, error: ShareRetry.Unavailable(), now: now, jitter: 1)) }
        XCTAssertEqual(retry.next(for: [invite]), now.addingTimeInterval(256))
        retry.clear(invite)
        XCTAssertNil(retry.next(for: [invite]))
        XCTAssertFalse(retry.failed(home, error: CKError(.permissionFailure), now: now, jitter: 1))
        XCTAssertNil(retry.next(for: [home]))
    }

    private func binding(_ home: House, role: ShareRole = .owner, archive: Archive? = nil) -> ShareBinding {
        var binding = ShareBinding(homeID: home.id, owner: "owner", account: role == .owner ? "owner" : "guest",
                                   role: role, published: true)
        binding.server = (archive ?? Archive(houses: [home])).shareSnapshot(home.id).mapValues {
            ShareServerRecord(value: $0, fields: Data(), changeTag: "v1")
        }
        return binding
    }

    private func temporaryStore() -> LocalStore {
        LocalStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }
}
