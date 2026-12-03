import CloudKit
import Foundation

extension HomeModel {
    var cloudConflicts: [ShareBatch] {
        if let share, share.role != .owner, cloudEnabled,
           cloudIdentityChanging || share.account != cloudAccountID { return [] }
        return (share?.conflicts ?? []) + (state.localShareDrafts?[house.id] ?? [])
    }

    var hasPendingInvitations: Bool {
        state.inviteDrafts?.isEmpty == false || state.invitations?.values.contains {
            $0.account == nil || $0.account == cloudAccountID
        } == true
    }

    var cloudRecoveries: [ShareRecovery] {
        guard shareAccount == .available, !cloudIdentityChanging, let account = cloudAccountID else { return [] }
        return (state.shareRecovery ?? []).filter { $0.account == account }
    }

    func queueCloudChanges(in draft: inout AppData, completionID: UUID?) throws -> Bool {
        var queued = false
        for (id, binding) in state.shares ?? [:] {
            let before = archive.shareSnapshot(id)
            let after = draft.archive.shareSnapshot(id)
            guard before != after else { continue }
            guard canEditHome(id), !after.isEmpty else { throw HomeError.readOnly }
            if binding.role != .owner {
                let unchanged = before.filter { $0.key.hasPrefix("Project-") || $0.key.hasPrefix("Home-") }
                    == after.filter { $0.key.hasPrefix("Project-") || $0.key.hasPrefix("Home-") }
                guard unchanged else { throw HomeError.readOnly }
            }
            if binding.published || binding.publicationBase != nil {
                let transaction = ShareBatch.difference(before, after, completionID: completionID)
                let edits = transaction.cloudEdits(transaction.edits)
                let changes = try ShareRequest.includingFence(edits, home: before["Home-" + id.uuidString])
                try ShareRequest.validate(changes, reserveFence: false)
                if completionID == nil, let baseline = editBaseline, baseline.homeID == id,
                   let conflict = baseline.conflictingDraft(transaction) {
                    guard !conflict.edits.isEmpty else { throw HomeError.shareChanged }
                    try update(cloudMerge: true) {
                        if $0.shares?[id]?.conflicts.contains(where: { $0.edits == conflict.edits }) == false {
                            $0.shares?[id]?.conflicts.append(conflict)
                        }
                    }
                    throw HomeError.shareConflict
                }
                draft.shares?[id]?.pending.append(transaction)
                queued = true
            }
        }
        return queued
    }

    func accountDidChange() {
        guard !Launch.testing else { return }
        cloudIdentityRevision += 1
        cloudRetry = ShareRetry()
        cloudRetryTask?.cancel()
        cloudIdentityChanging = true
        shareAccount = .checking
        syncReminders()
        scheduleCloudSync()
    }

    func scheduleCloudSync() {
        guard cloudEnabled else { return }
        cloudNeedsSync = true
        guard cloudForeground, !loadingArchive, !cloudBusy else { return }
        cloudBusy = true
        cloudSyncTask = Task { [weak self] in
            guard let self else { return }
            while self.cloudNeedsSync && self.cloudForeground {
                self.cloudNeedsSync = false
                await self.syncCloud(background: false)
            }
            self.cloudBusy = false
            self.cloudSyncTask = nil
            self.armCloudRetry()
        }
    }

    func syncForPush(window: Duration = .seconds(24)) async -> SharePushResult {
        guard cloudEnabled, !cloudBusy else { return .failed }
        cloudBusy = true
        return await SharePushCompletion.run(window: window) {
            defer {
                self.cloudBusy = false
                self.armCloudRetry()
                if self.cloudNeedsSync { self.scheduleCloudSync() }
            }
            await self.loadArchive()
            guard !Task.isCancelled, self.startupFailure == nil else { return .failed }
            let before = self.archive
            let roles = self.state.shares?.mapValues(\.role)
            let deferredReminders = self.state.deferredReminderTasks
            await self.syncCloud(background: true)
            await self.waitForReminders()
            let changed = self.archive != before || self.state.shares?.mapValues(\.role) != roles
                || self.state.deferredReminderTasks != deferredReminders
            return SharePushResult(changed: changed, failed: self.cloudFailure || Task.isCancelled)
        }
    }

    func stageInvitation(_ metadata: CKShare.Metadata) {
        guard !Launch.testing else { return }
        if loadingArchive { startupInvitations.append(metadata); return }
        do {
            let zone = metadata.share.recordID.zoneID
            guard metadata.containerIdentifier == CloudShareStore.containerID,
                  metadata.share.recordID.recordName == CKRecordNameZoneWideShare,
                  ShareBinding.homeID(zoneName: zone.zoneName) != nil else { throw HomeError.invalid }
            let data = try NSKeyedArchiver.archivedData(withRootObject: metadata, requiringSecureCoding: true)
            try update(cloudMerge: true) {
                if $0.invitations == nil { $0.invitations = [:] }
                let account = shareAccount == .available && !cloudIdentityChanging ? cloudAccountID : nil
                let prefix = zone.ownerName + "/" + zone.zoneName + "/"
                let key = $0.invitations?.first(where: {
                    $0.key.hasPrefix(prefix) && $0.value.account == account
                })?.key ?? prefix + (account ?? "pending")
                if $0.invitations?[key] == nil || metadata.participantStatus == .removed {
                    $0.invitations?[key] = InviteProgress(metadata: data, account: account)
                }
            }
            if panel?.id != Panel.sharing.id { present(.sharing) }
            scheduleCloudSync()
        } catch { show(error) }
    }

    private func verifyAccount() async throws -> String? {
        let revision = cloudIdentityRevision
        let (status, account) = try await cloud.account()
        try verifyAccountRevision(revision)
        let previousAccount = cloudAccountID
        shareAccount = status
        guard let account else {
            if status == .signedOut {
                try await discardMismatchedBindings(account: nil, revision: revision)
                cloudAccountID = nil
                cloudSubscribed = false
                cloudRetry = ShareRetry()
                cloudIdentityChanging = false
                syncReminders()
            } else { throw ShareRetry.Unavailable() }
            return nil
        }
        if let previousAccount, previousAccount != account {
            cloudSubscribed = false
            cloudRetry = ShareRetry()
        }
        try await discardMismatchedBindings(account: account, revision: revision)
        cloudAccountID = account
        cloudIdentityChanging = false
        syncReminders()
        return account
    }

    private func discardMismatchedBindings(account: String?, revision: Int) async throws {
        while true {
            let invalid = (state.shares ?? [:]).values.filter { $0.role != .owner && $0.account != account }
            guard !invalid.isEmpty else { return }
            cloudIdentityChanging = true
            if try await updateFromCloud(check: { try verifyAccountRevision(revision) }, { draft in
                for binding in invalid { Self.detach(binding, in: &draft) }
            }) {
                repairSelection(afterRemoving: invalid.map(\.homeID))
                return
            }
        }
    }

    private func syncCloud(background: Bool) async {
        cloudFailure = false
        cloudStorageFull = false
        do {
            guard background || cloudRetry.ready(.account) else { return }
            guard let account = try await verifyAccount() else { return }
            cloudRetry.clear(.account)
            let revision = cloudIdentityRevision
            let bindings = (state.shares ?? [:]).values.filter { $0.account == account }
                .sorted { ($0.role == .owner ? 1 : 0, $0.zoneName) < ($1.role == .owner ? 1 : 0, $1.zoneName) }
            if background {
                var available: [UUID] = []
                for binding in bindings where binding.published && binding.deleteRequested != true && binding.stopRequested != true {
                    if await runCloud(.home(binding.homeID), background: true, {
                        try await self.refreshAccess(binding, revision: revision, background: true)
                    }), state.shares?[binding.homeID]?.stopRequested != true {
                        available.append(binding.homeID)
                    }
                }
                for id in available {
                    _ = await runCloud(.home(id), background: true) {
                        try await self.sync(id, revision: revision, background: true)
                    }
                }
                return
            }
            if let legacy = state.inviteDrafts, !legacy.isEmpty {
                try update(cloudMerge: true) {
                    if $0.invitations == nil { $0.invitations = [:] }
                    for (key, data) in legacy where $0.invitations?[key] == nil {
                        $0.invitations?[key] = InviteProgress(metadata: data, account: account)
                    }
                    $0.inviteDrafts = nil
                }
            }
            for (key, progress) in state.invitations ?? [:] where progress.account == nil || progress.account == account {
                _ = await runCloud(.invitation(key)) {
                    do { try await self.acceptInvitation(key: key, progress: progress, account: account, revision: revision) }
                    catch is CloudShareStore.AccessRevoked {
                        try self.verifyAccountRevision(revision)
                        try self.update(cloudMerge: true) { $0.invitations?[key] = nil }
                        self.cloudFailure = true
                    }
                }
            }
            if !cloudSubscribed && state.shares?.values.contains(where: { $0.published && $0.account == account }) == true {
                _ = await runCloud(.subscription) {
                    try await self.cloud.subscribe()
                    try self.verifyAccountRevision(revision)
                    self.cloudSubscribed = true
                }
            }
            for binding in bindings {
                let id = binding.homeID
                _ = await runCloud(.home(id)) {
                    try self.verifyAccountRevision(revision)
                    guard let current = self.state.shares?[id] else { return }
                    if current.deleteRequested == true || current.stopRequested == true {
                        try await self.finishRemoving(current, revision: revision)
                    } else if current.published {
                        try await self.refreshAccess(current, revision: revision)
                        try await self.sync(id, revision: revision)
                    } else if current.publicationBase != nil {
                        let title = self.archive.houses.first(where: { $0.id == id })?.name ?? ""
                        _ = try await self.publish(current, title: title, revision: revision)
                        self.cloudNeedsSync = true
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            shareAccount = .unavailable
            cloudFailure = true
            cloudStorageFull = LocalStore.isOutOfSpace(error)
            cloudRetry.failed(.account, error: error)
        }
    }

    private func verifyAccountRevision(_ revision: Int) throws {
        try Task.checkCancellation()
        guard revision == cloudIdentityRevision else { throw CancellationError() }
    }

    @discardableResult
    private func runCloud(_ key: ShareRetry.Key, background: Bool = false,
                          _ operation: () async throws -> Void) async -> Bool {
        guard !Task.isCancelled, background || cloudRetry.ready(key) else { return false }
        do {
            try await operation()
            if !background { cloudRetry.clear(key) }
            if case .home(let id) = key { cloudIssueHomes.remove(id) }
            return true
        } catch is CancellationError {
            return false
        } catch {
            if !background { cloudRetry.failed(key, error: error) }
            if case .home(let id) = key { cloudIssueHomes.insert(id) }
            cloudFailure = true
            cloudStorageFull = cloudStorageFull || LocalStore.isOutOfSpace(error)
            return false
        }
    }

    private func armCloudRetry() {
        cloudRetryTask?.cancel()
        cloudRetryTask = nil
        var eligible: Set<ShareRetry.Key> = [.account]
        if let account = cloudAccountID, shareAccount == .available {
            eligible.formUnion((state.shares ?? [:]).values.filter { $0.account == account }.map { .home($0.homeID) })
            eligible.formUnion((state.invitations ?? [:]).filter { $0.value.account == nil || $0.value.account == account }
                .keys.map { .invitation($0) })
            if !cloudSubscribed, state.shares?.values.contains(where: { $0.published && $0.account == account }) == true {
                eligible.insert(.subscription)
            }
        }
        guard cloudForeground, let next = cloudRetry.next(for: eligible) else { return }
        let delay = max(0, next.timeIntervalSinceNow)
        cloudRetryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.scheduleCloudSync()
        }
    }

    private func acceptInvitation(key: String, progress: InviteProgress, account: String, revision: Int) async throws {
        try verifyAccountRevision(revision)
        var progress = progress
        if progress.account == nil {
            progress.account = account
            try update(cloudMerge: true) { $0.invitations?[key] = progress }
        }
        let accepted: ShareBinding
        if let saved = progress.accepted {
            accepted = saved
        } else {
            guard let metadata = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKShare.Metadata.self, from: progress.metadata)
            else { throw HomeError.invalid }
            let result: CKShare
            do { result = try await cloud.accept(metadata) }
            catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem {
                throw ShareRetry.InvitationNotReady()
            } catch let error as CKError where error.code == .userDeletedZone || error.code == .permissionFailure {
                throw CloudShareStore.AccessRevoked()
            }
            try verifyAccountRevision(revision)
            let zone = result.recordID.zoneID
            let role: ShareRole = metadata.participantRole == .owner ? .owner
                : metadata.participantPermission == .readWrite ? .editor : .viewer
            guard let home = ShareBinding.homeID(zoneName: zone.zoneName) else { throw HomeError.invalid }
            let owner = role == .owner ? account : zone.ownerName
            guard role == .owner || (owner != account && owner != CKCurrentUserDefaultName) else { throw HomeError.invalid }
            accepted = ShareBinding(homeID: home, owner: owner, account: account, role: role, published: true)
            guard state.invitations?[key] == progress else { throw CancellationError() }
            progress.accepted = accepted
            try update(cloudMerge: true) { $0.invitations?[key] = progress }
        }
        let home = accepted.homeID
        var imported = accepted
        var snapshot: [String: ShareValue]?
        if let existing = state.shares?[home] {
            guard existing.owner == accepted.owner, existing.account == account, existing.published
            else { throw HomeError.invalid }
        } else {
            guard !archive.houses.contains(where: { $0.id == home }) else { throw HomeError.duplicate }
            var binding: ShareBinding
            do {
                var verified = accepted
                let share = try await cloud.fetchShare(accepted)
                verified.role = try cloud.role(for: share, importing: true)
                guard (verified.role == .owner) == (accepted.role == .owner) else { throw HomeError.invalid }
                binding = try await cloud.pull(verified)
            } catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem {
                throw ShareRetry.InvitationNotReady()
            } catch let error as CKError where error.code == .userDeletedZone || error.code == .permissionFailure {
                throw CloudShareStore.AccessRevoked()
            }
            try verifyAccountRevision(revision)
            if binding.role == .editor {
                let recoveries = (state.shareRecovery ?? []).filter {
                    $0.account == account && $0.owner == binding.owner && $0.house.id == home
                }
                for recovery in recoveries {
                    binding.pending += recovery.drafts.filter { recovery.pendingIDs?.contains($0.id) == true }
                    binding.conflicts += recovery.drafts.filter { recovery.pendingIDs?.contains($0.id) != true }
                }
            }
            snapshot = try binding.reconcile()
            imported = binding
        }
        guard try await updateFromCloud(check: { try verifyAccountRevision(revision) }, {
            guard $0.invitations?[key] == progress else { throw CancellationError() }
            try $0.importInvitation(key, binding: imported, snapshot: snapshot)
        }) else { throw ShareRetry.InvitationNotReady() }
        cloudNeedsSync = true
        resetHomeNavigation()
        syncReminders()
        notify(L.t("share.joined"))
    }

    private func refreshAccess(_ binding: ShareBinding, revision: Int, background: Bool = false) async throws {
        let id = binding.homeID
        try verifyAccountRevision(revision)
        do {
            let share = try await cloud.fetchShare(binding)
            let role = try cloud.role(for: share)
            guard (role == .owner) == (binding.role == .owner) else { throw HomeError.invalid }
            try verifyAccountRevision(revision)
            if state.shares?[id]?.role != role {
                try update(cloudMerge: true) { $0.shares?[id]?.role = role }
            }
        } catch let error as CKError where CloudShareStore.lostAccess(error, owner: binding.role == .owner) {
            try verifyAccountRevision(revision)
            if binding.role == .owner {
                try update(cloudMerge: true) { $0.shares?[id]?.stopRequested = true }
                if !background { try await finishRemoving(binding, revision: revision) }
            } else {
                try await detachFromCloud(id, revision: revision)
            }
        } catch is CloudShareStore.AccessRevoked {
            try verifyAccountRevision(revision)
            guard binding.role != .owner else { throw HomeError.invalid }
            try await detachFromCloud(id, revision: revision)
        }
    }

    private func sync(_ id: UUID, revision: Int, background: Bool = false) async throws {
        var collisions = 0
        while var binding = state.shares?[id], binding.published,
              binding.deleteRequested != true, binding.stopRequested != true {
            try verifyAccountRevision(revision)
            let remote: ShareBinding
            let checksDeleteFence = !background && binding.pending.contains(where: \.deletesProject)
            let homeTag: String?
            do {
                homeTag = checksDeleteFence ? try await cloud.homeChangeTag(binding) : nil
                remote = try await cloud.pull(binding, includeAssets: !background)
                if checksDeleteFence, homeTag != remote.server["Home-" + id.uuidString]?.changeTag {
                    throw ShareRetry.Unavailable()
                }
            }
            catch let deferred as CloudShareStore.DeferredAssets {
                try verifyAccountRevision(revision)
                if !deferred.staleReminders.isEmpty {
                    guard try await updateFromCloud(check: { try verifyAccountRevision(revision) }, {
                        if $0.deferredReminderTasks == nil { $0.deferredReminderTasks = [:] }
                        $0.deferredReminderTasks?[id, default: []].formUnion(deferred.staleReminders)
                    }) else { continue }
                    syncReminders()
                }
                return
            }
            catch let error as CKError where CloudShareStore.lostAccess(error, owner: binding.role == .owner) {
                try verifyAccountRevision(revision)
                try await refreshAccess(binding, revision: revision, background: background)
                if state.shares?[id] == nil { return }
                throw error
            }
            try verifyAccountRevision(revision)
            guard let latest = state.shares?[id], latest.account == binding.account else { return }
            guard latest.deleteRequested != true, latest.stopRequested != true else { return }
            let current = archive.shareSnapshot(id)
            let dependencies = current.merging(latest.serverValues) { value, _ in value }
            binding = remote
            binding.pending = latest.pending.map { $0.retainingDependencies(from: dependencies) }
            binding.conflicts = latest.conflicts.map { $0.retainingDependencies(from: dependencies) }
            let snapshot = try binding.reconcile()
            if binding != latest || snapshot != current || state.deferredReminderTasks?[id] != nil {
                guard try await updateFromCloud(check: { try verifyAccountRevision(revision) }, {
                    try $0.archive.replaceSharedHome(id, with: snapshot)
                    $0.shares?[id] = binding
                    $0.deferredReminderTasks?[id] = nil
                }) else { continue }
                syncReminders()
            }
            if background { return }
            let cleanup = binding.role == .owner ? binding.retiredProjectChildren : []
            let batch = binding.pending.first
            let edits: [ShareEdit]
            if !cleanup.isEmpty {
                edits = try ShareRequest.prefix(cleanup, reserveFence: true)
            } else if let batch, let remaining = batch.unapplied(in: binding.serverValues) {
                if batch.deletesProject && !checksDeleteFence { continue }
                edits = batch.cloudEdits(remaining)
            } else { return }
            guard !edits.isEmpty else { return }
            do {
                try await cloud.upload(edits, binding: binding)
                try verifyAccountRevision(revision)
                collisions = 0
            } catch let error as CKError where CloudShareStore.concurrent(error) && collisions < 2 {
                collisions += 1
            } catch where cleanup.isEmpty && (error as? HomeError == .shareTooLarge ||
                                                CloudShareStore.permanentWriteFailure(error)) {
                guard let batch else { throw error }
                try verifyAccountRevision(revision)
                try update(cloudMerge: true) { $0.shares?[id]?.quarantine(batch) }
            }
        }
    }

    func openCloudController(invitation: ShareRole?) async -> OpenShare? {
        guard !cloudBusy, cloudEnabled else { return nil }
        cloudBusy = true
        let id = house.id
        let title = house.name
        let revision = cloudIdentityRevision
        cloudFailure = false
        cloudStorageFull = false
        defer {
            cloudBusy = false
            armCloudRetry()
            if cloudNeedsSync { scheduleCloudSync() }
        }
        do {
            guard cloudRetry.ready(.account), cloudRetry.ready(.home(id)) else { return nil }
            guard let account = try await verifyAccount(), house.id == id else { return nil }
            var binding = state.shares?[id] ?? ShareBinding(homeID: id, owner: account, account: account, role: .owner)
            guard binding.account == account, binding.deleteRequested != true, binding.stopRequested != true else { return nil }
            let result: CKShare
            if binding.published {
                if !binding.pending.isEmpty, invitation != nil {
                    try await refreshAccess(binding, revision: revision)
                    try await sync(id, revision: revision)
                }
                guard let latest = state.shares?[id], latest.published,
                      invitation == nil || (latest.pending.isEmpty && latest.conflicts.isEmpty) else { throw HomeError.invalid }
                result = try await cloud.fetchShare(latest)
            } else {
                guard invitation != nil else { return nil }
                if binding.publicationBase == nil {
                    let snapshot = archive.shareSnapshot(id)
                    for value in snapshot.values {
                        try ShareRequest.validate([ShareEdit(key: value.key, before: nil, after: value)], reserveFence: false)
                    }
                    binding.publicationBase = snapshot
                    try update(cloudMerge: true) {
                        if $0.shares == nil { $0.shares = [:] }
                        $0.shares?[id] = binding
                    }
                }
                result = try await publish(binding, title: title, revision: revision)
                cloudNeedsSync = true
            }
            try verifyAccountRevision(revision)
            guard house.id == id else { return nil }
            let role = try cloud.role(for: result)
            guard invitation == nil || role == .owner else { throw HomeError.readOnly }
            guard let latest = state.shares?[id], latest.deleteRequested != true, latest.stopRequested != true
            else { return nil }
            return OpenShare(share: result, binding: latest, title: title, invitation: invitation)
        } catch is CancellationError {
            return nil
        } catch {
            cloudRetry.failed(.home(id), error: error)
            show(error)
            cloudIssueHomes.insert(id)
            cloudFailure = true
            cloudStorageFull = LocalStore.isOutOfSpace(error)
            return nil
        }
    }

    private func publish(_ binding: ShareBinding, title: String, revision: Int) async throws -> CKShare {
        guard let base = binding.publicationBase else { throw HomeError.invalid }
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        let check = {
            try self.verifyAccountRevision(revision)
            guard ContinuousClock.now < deadline else { throw ShareRetry.Unavailable() }
            guard self.state.shares?[binding.homeID]?.deleteRequested != true else { throw CancellationError() }
        }
        try check()
        let share = try await cloud.prepare(binding, snapshot: base, title: title, check: check) {
            guard self.state.shares?[binding.homeID]?.publicationStaged != true else { return }
            try self.update(cloudMerge: true) { $0.shares?[binding.homeID]?.publicationStaged = true }
        }
        try check()
        var current = try await cloud.pull(binding)
        try check()
        let id = binding.homeID
        guard let latest = state.shares?[id], latest.account == binding.account,
              latest.deleteRequested != true, latest.stopRequested != true else { throw CancellationError() }
        let snapshot = try current.finishPublication(from: latest, local: archive.shareSnapshot(id))
        guard try await updateFromCloud(check: check, {
            try $0.archive.replaceSharedHome(id, with: snapshot)
            $0.shares?[id] = current
        }) else { throw ShareRetry.Unavailable() }
        syncReminders()
        cloudRetry.clear(.home(id))
        return share
    }

    func requestHomeDeletion(_ id: UUID) throws {
        guard isOwnedHome(id), archive.houses.contains(where: { $0.id == id }) else { throw HomeError.readOnly }
        if state.shares?[id] != nil {
            try update(cloudMerge: true) { $0.shares?[id]?.deleteRequested = true }
            syncReminders()
            scheduleCloudSync()
        } else {
            try update(cloudMerge: true) { Self.removeLocalHome(id, in: &$0) }
            repairSelection(afterRemoving: [id])
        }
    }

    func stoppedSharing(_ item: OpenShare, binding: ShareBinding) {
        let id = binding.homeID
        guard state.shares?[id]?.account == binding.account, state.shares?[id]?.owner == binding.owner,
              item.share.recordID.zoneID.zoneName == binding.zoneName else { return }
        act {
            if binding.role == .owner {
                try update(cloudMerge: true) { $0.shares?[id]?.stopRequested = true }
                scheduleCloudSync()
            } else {
                try detachShare(id)
            }
        }
    }

    private func finishRemoving(_ binding: ShareBinding, revision: Int) async throws {
        try verifyAccountRevision(revision)
        guard binding.role == .owner, binding.account == cloudAccountID else { throw HomeError.readOnly }
        try await cloud.deleteZone(binding)
        try verifyAccountRevision(revision)
        let id = binding.homeID
        while let current = state.shares?[id] {
            let delete = current.deleteRequested == true
            if try await updateFromCloud(check: { try verifyAccountRevision(revision) }, { draft in
                if delete { Self.removeLocalHome(id, in: &draft) }
                else { Self.detach(current, in: &draft) }
            }) {
                repairSelection(afterRemoving: delete ? [id] : [])
                return
            }
        }
    }

    func setSharedReminders(_ enabled: Bool) {
        let id = house.id
        act {
            try update {
                if $0.sharedReminders == nil { $0.sharedReminders = [] }
                if enabled { $0.sharedReminders?.insert(id) } else { $0.sharedReminders?.remove(id) }
            }
            syncReminders()
        }
    }

    func reapplyCloudDraft(_ batch: ShareBatch, restoreMissing: Bool = false) {
        let id = house.id
        act {
            guard canEdit, !cloudIdentityChanging else { throw HomeError.readOnly }
            var updated = archive.shareSnapshot(id)
            guard restoreMissing || !batch.restoresRecords(in: updated) else { throw HomeError.shareChanged }
            updated.merge(batch.missingDependencies(in: updated)) { value, _ in value }
            batch.apply(to: &updated)
            try update { draft in
                try draft.archive.replaceSharedHome(id, with: updated)
                draft.shares?[id]?.conflicts.removeAll { $0.id == batch.id }
                draft.localShareDrafts?[id]?.removeAll { $0.id == batch.id }
            }
            syncReminders()
            notify(L.t("saved"))
        }
    }

    func recoverCloudDraft(_ batch: ShareBatch, recovery: ShareRecovery) {
        act {
            guard cloudRecoveries.contains(where: { $0.id == recovery.id && $0.drafts.contains(batch) })
            else { throw HomeError.readOnly }
            let fragment = try recovery.localCopy(of: batch)
            try update {
                try $0.archive.append(fragment)
                try $0.archive.validateLocalStorage()
                $0.selectedHome = fragment.houses.first?.id
                let index = $0.shareRecovery?.firstIndex { $0.id == recovery.id }
                if let index { $0.shareRecovery?[index].drafts.removeAll { $0.id == batch.id } }
                if let index { $0.shareRecovery?[index].pendingIDs?.remove(batch.id) }
                $0.shareRecovery?.removeAll { $0.drafts.isEmpty }
            }
            self.resetHomeNavigation()
            self.syncReminders()
            self.notify(L.t("saved"))
        }
    }

    func saveCloudDraftLocally(_ batch: ShareBatch) {
        let id = house.id
        act {
            guard cloudConflicts.contains(batch), share?.role == .owner || share == nil ||
                    (!cloudIdentityChanging && share?.account == cloudAccountID) else { throw HomeError.readOnly }
            let copy = ShareRecovery(account: "", owner: "",
                                     house: ShareHouse(id: id, name: house.name, building: house.building), drafts: [batch])
            let fragment = try copy.localCopy(of: batch)
            try update {
                try $0.archive.append(fragment)
                try $0.archive.validateLocalStorage()
                $0.shares?[id]?.conflicts.removeAll { $0.id == batch.id }
                $0.localShareDrafts?[id]?.removeAll { $0.id == batch.id }
                $0.selectedHome = fragment.houses.first?.id
            }
            self.resetHomeNavigation()
            self.syncReminders()
            self.notify(L.t("saved"))
        }
    }

    func discardCloudDraft(_ id: UUID) {
        guard cloudConflicts.contains(where: { $0.id == id }) else { return }
        let home = house.id
        act {
            try update {
                $0.shares?[home]?.conflicts.removeAll { $0.id == id }
                $0.localShareDrafts?[home]?.removeAll { $0.id == id }
            }
        }
    }

    private func detachShare(_ id: UUID) throws {
        guard let binding = state.shares?[id] else { return }
        try update(cloudMerge: true) { Self.detach(binding, in: &$0) }
        repairSelection(afterRemoving: binding.role == .owner ? [] : [id])
    }

    private func detachFromCloud(_ id: UUID, revision: Int) async throws {
        while let binding = state.shares?[id] {
            if try await updateFromCloud(check: { try verifyAccountRevision(revision) }, {
                Self.detach(binding, in: &$0)
            }) {
                repairSelection(afterRemoving: binding.role == .owner ? [] : [id])
                return
            }
        }
    }

    static func detach(_ binding: ShareBinding, in draft: inout AppData) {
        let id = binding.homeID
        if binding.role != .owner {
            let snapshot = draft.archive.shareSnapshot(id)
            let fallback = snapshot.merging(binding.serverValues) { value, _ in value }
            let saved = (binding.pending + binding.conflicts).map { $0.retainingDependencies(from: fallback) }
            let pending = Set(binding.pending.map(\.id))
            if !saved.isEmpty, case .home(let house) = fallback["Home-" + id.uuidString] {
                if draft.shareRecovery == nil { draft.shareRecovery = [] }
                if let index = draft.shareRecovery?.firstIndex(where: {
                    $0.account == binding.account && $0.owner == binding.owner && $0.house.id == id
                }) {
                    let existing = Set(draft.shareRecovery?[index].drafts.map(\.id) ?? [])
                    draft.shareRecovery?[index].drafts += saved.filter { !existing.contains($0.id) }
                    let existingPending = draft.shareRecovery?[index].pendingIDs ?? []
                    draft.shareRecovery?[index].pendingIDs = existingPending.union(pending.subtracting(existing))
                } else {
                    draft.shareRecovery?.append(ShareRecovery(account: binding.account, owner: binding.owner,
                                                               house: house, drafts: saved, pendingIDs: pending))
                }
            }
            removeLocalHome(id, in: &draft)
        } else if !binding.conflicts.isEmpty {
            if draft.localShareDrafts == nil { draft.localShareDrafts = [:] }
            draft.localShareDrafts?[id, default: []] += binding.conflicts
        }
        draft.shares?[id] = nil
        draft.sharedReminders?.remove(id)
        draft.deferredReminderTasks?[id] = nil
    }

    static func removeLocalHome(_ id: UUID, in draft: inout AppData) {
        for entry in draft.archive.log where entry.homeID == id { draft.reviewUse?[entry.id] = nil }
        draft.archive.removeHome(id)
        draft.shares?[id] = nil
        draft.localShareDrafts?[id] = nil
        draft.sharedReminders?.remove(id)
        draft.deferredReminderTasks?[id] = nil
        if draft.archive.houses.isEmpty { draft.archive.houses = [House(name: L.t("my.home"))] }
        if draft.selectedHome == id { draft.selectedHome = draft.archive.houses.first?.id }
    }

    private func repairSelection(afterRemoving homes: [UUID]) {
        for id in homes { cloudIssueHomes.remove(id) }
        clearSharedNotifications(for: homes)
        if !homes.isEmpty {
            resetHomeNavigation()
            if panel?.id != Panel.sharing.id && panel?.id != Panel.settings.id { panel = nil }
        }
        syncReminders()
    }

    private func resetHomeNavigation() {
        todayPath = []
        archivePath = []
        clearCloudUndo()
    }
}
