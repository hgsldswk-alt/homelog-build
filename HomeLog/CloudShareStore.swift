import CloudKit
import Foundation

enum ShareAccount: Equatable {
    case checking, available, signedOut, unavailable
}

struct OpenShare: Identifiable {
    let share: CKShare
    let binding: ShareBinding
    let title: String
    let invitation: ShareRole?
    var id: CKRecord.ID { share.recordID }
}

@MainActor
final class CloudShareStore {
    struct AccessRevoked: Error {}

    static let containerID = "iCloud.com.hgsldswk.homelog"
    let container = CKContainer(identifier: CloudShareStore.containerID)

    func account() async throws -> (ShareAccount, String?) {
        switch try await container.accountStatus() {
        case .available: return (.available, try await container.userRecordID().recordName)
        case .noAccount: return (.signedOut, nil)
        default: return (.unavailable, nil)
        }
    }

    func subscribe() async throws {
        for database in [container.privateCloudDatabase, container.sharedCloudDatabase] {
            let id = database.databaseScope == .private ? "homelog-private" : "homelog-shared"
            do { _ = try await database.subscription(for: id); continue }
            catch let error as CKError where error.code == .unknownItem {}
            let subscription = CKDatabaseSubscription(subscriptionID: id)
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            _ = try await database.save(subscription)
        }
    }

    func zone(_ binding: ShareBinding) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: binding.zoneName,
                        ownerName: binding.role == .owner ? CKCurrentUserDefaultName : binding.owner)
    }

    func database(_ binding: ShareBinding) -> CKDatabase {
        binding.role == .owner ? container.privateCloudDatabase : container.sharedCloudDatabase
    }

    func fetchShare(_ binding: ShareBinding) async throws -> CKShare {
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone(binding))
        guard let share = try await database(binding).record(for: id) as? CKShare,
              share.recordID == id, share.publicPermission == .none else { throw HomeError.invalid }
        return share
    }

    func homeChangeTag(_ binding: ShareBinding) async throws -> String? {
        let id = CKRecord.ID(recordName: "Home-" + binding.homeID.uuidString, zoneID: zone(binding))
        return try await database(binding).record(for: id).recordChangeTag
    }

    func role(for share: CKShare, importing: Bool = false) throws -> ShareRole {
        guard let participant = share.currentUserParticipant else {
            if importing { throw ShareRetry.InvitationNotReady() }
            throw AccessRevoked()
        }
        if participant.role == .owner { return .owner }
        if participant.acceptanceStatus == .removed { throw AccessRevoked() }
        guard participant.acceptanceStatus == .accepted else {
            if importing { throw ShareRetry.InvitationNotReady() }
            throw HomeError.missing
        }
        switch participant.permission {
        case .readWrite: return .editor
        case .readOnly: return .viewer
        default: throw HomeError.readOnly
        }
    }

    func accept(_ metadata: CKShare.Metadata) async throws -> CKShare {
        guard metadata.containerIdentifier == Self.containerID,
              metadata.share.recordID.recordName == CKRecordNameZoneWideShare,
              ShareBinding.homeID(zoneName: metadata.share.recordID.zoneID.zoneName) != nil else {
            throw HomeError.invalid
        }
        if metadata.participantStatus == .removed { throw AccessRevoked() }
        let id = metadata.share.recordID
        let owner = metadata.participantRole == .owner
        let db = owner ? container.privateCloudDatabase : container.sharedCloudDatabase
        let localID = owner
            ? CKRecord.ID(recordName: id.recordName, zoneID: CKRecordZone.ID(zoneName: id.zoneID.zoneName,
                                                                           ownerName: CKCurrentUserDefaultName)) : id
        do {
            guard let existing = try await db.record(for: localID) as? CKShare, existing.recordID == localID
            else { throw HomeError.invalid }
            if owner || existing.currentUserParticipant?.acceptanceStatus == .accepted { return existing }
        } catch let failure as CKError where !owner && metadata.participantStatus != .accepted && Self.lostAccess(failure) {}
        let share = try await container.accept(metadata)
        guard share.recordID == metadata.share.recordID else { throw HomeError.invalid }
        return share
    }

    struct DeferredAssets: Error {
        let staleReminders: Set<UUID>
    }

    func pull(_ value: ShareBinding, includeAssets: Bool = true) async throws -> ShareBinding {
        var binding = value
        var token: CKServerChangeToken?
        if let data = binding.token {
            token = try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
        }
        let zoneID = zone(binding)
        let db = database(binding)
        var deferred = false
        let result = try await ShareZoneRead.pull(from: binding.server, token: token) { token in
            try Task.checkCancellation()
            let page: (modificationResultsByID: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, Error>],
                       deletions: [CKDatabase.RecordZoneChange.Deletion], changeToken: CKServerChangeToken, moreComing: Bool)
            let keys = includeAssets ? nil : ["home", "deleted", "revision", "payload"]
            do { page = try await db.recordZoneChanges(inZoneWith: zoneID, since: token, desiredKeys: keys) }
            catch let error as CKError where error.code == .changeTokenExpired { throw ShareZoneRead.ExpiredToken() }
            var removed: [String] = []
            for deletion in page.deletions {
                guard deletion.recordID.zoneID == zoneID else { throw HomeError.invalid }
                removed.append(deletion.recordID.recordName)
            }
            var changed: [String: ShareServerRecord] = [:]
            for (id, result) in page.modificationResultsByID {
                try Task.checkCancellation()
                guard id.zoneID == zoneID else { throw HomeError.invalid }
                if id.recordName == CKRecordNameZoneWideShare { continue }
                let record = try result.get().record
                guard record.recordID == id else { throw HomeError.invalid }
                if !includeAssets, id.recordName.hasPrefix("Media-"),
                   (record["deleted"] as? NSNumber)?.boolValue == false {
                    deferred = true
                    continue
                }
                changed[id.recordName] = try await self.unpack(record, homeID: value.homeID)
            }
            return ShareZoneRead.Page(records: changed, deletions: removed, token: page.changeToken, more: page.moreComing)
        }
        if deferred {
            throw DeferredAssets(staleReminders: ShareBinding.staleReminders(before: binding.server, after: result.records))
        }
        binding.server = result.records
        binding.token = try NSKeyedArchiver.archivedData(withRootObject: result.token, requiringSecureCoding: true)
        return binding
    }

    func upload(_ edits: [ShareEdit], binding: ShareBinding, fence: Bool = true) async throws {
        guard !edits.isEmpty else { return }
        let zoneID = zone(binding)
        let folder = try FileAccess.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let homeKey = "Home-" + binding.homeID.uuidString
        let changes = fence ? try ShareRequest.includingFence(edits, home: binding.server[homeKey]?.value) : edits
        try ShareRequest.validate(changes, reserveFence: false)
        let assets = changes.compactMap { edit -> (String, Data)? in
            guard case .media(let attachment) = edit.after else { return nil }
            return (attachment.id.uuidString, attachment.bytes)
        }
        if !assets.isEmpty {
            try await Task.detached(priority: .utility) {
                for (name, bytes) in assets { try bytes.write(to: folder.appendingPathComponent(name)) }
            }.value
            try Task.checkCancellation()
        }
        let records = try changes.map { edit in
            try pack(edit, previous: binding.server[edit.key], zone: zoneID, homeID: binding.homeID, folder: folder)
        }
        let result = try await database(binding).modifyRecords(saving: records, deleting: [],
                                                               savePolicy: .ifServerRecordUnchanged, atomically: true)
        let failures = records.compactMap { record -> Error? in
            switch result.saveResults[record.recordID] {
            case .success?: return nil
            case .failure(let failure)?: return failure
            case nil: return HomeError.invalid
            }
        }
        if let error = failures.first(where: { ($0 as? CKError)?.code != .batchRequestFailed }) ?? failures.first {
            throw error
        }
    }

    func prepare(_ binding: ShareBinding, snapshot: [String: ShareValue], title: String,
                 check: () throws -> Void, markStaged: () throws -> Void) async throws -> CKShare {
        guard binding.role == .owner, !binding.published else { throw HomeError.invalid }
        let id = zone(binding)
        let db = database(binding)
        do { _ = try await db.recordZone(for: id) }
        catch let failure as CKError where Self.missingZone(failure) {
            try check()
            _ = try await db.save(CKRecordZone(zoneID: id))
        }
        try check()
        var current = try await pull(binding)
        do {
            let existing = try await fetchShare(binding)
            return existing
        } catch let failure as CKError where failure.code == .unknownItem {}

        let difference = ShareBatch.difference(current.serverValues, snapshot)
        var remaining = difference.edits[...]
        while !remaining.isEmpty {
            let slice = try ShareRequest.prefix(Array(remaining.prefix(ShareRequest.maxRecords)), reserveFence: false)
            try await uploadStaged(slice, binding: current, check: check)
            remaining = remaining.dropFirst(slice.count)
        }
        current.token = nil
        current = try await pull(current)
        guard current.serverValues == snapshot else { throw HomeError.invalid }
        try check()
        try markStaged()

        do { return try await fetchShare(binding) }
        catch let failure as CKError where failure.code == .unknownItem {
            try check()
            let share = CKShare(recordZoneID: id)
            share.publicPermission = .none
            share[CKShare.SystemFieldKey.title] = title as CKRecordValue
            guard let saved = try await db.save(share) as? CKShare else { throw HomeError.invalid }
            return saved
        }
    }

    private func uploadStaged(_ edits: [ShareEdit], binding: ShareBinding, check: () throws -> Void) async throws {
        try check()
        do { try await upload(edits, binding: binding, fence: false) }
        catch let error as CKError where error.code == .limitExceeded && edits.count > 1 {
            let center = edits.count / 2
            try await uploadStaged(Array(edits[..<center]), binding: binding, check: check)
            try await uploadStaged(Array(edits[center...]), binding: binding, check: check)
        }
    }

    func deleteZone(_ binding: ShareBinding) async throws {
        guard binding.role == .owner else { throw HomeError.readOnly }
        do { _ = try await database(binding).deleteRecordZone(withID: zone(binding)) }
        catch let error as CKError where Self.missingZone(error) || error.code == .unknownItem {}
    }

    static func missingZone(_ error: CKError) -> Bool {
        error.code == .zoneNotFound || error.code == .userDeletedZone
    }

    static func lostAccess(_ error: CKError, owner: Bool = false) -> Bool {
        missingZone(error) || error.code == .unknownItem || (!owner && error.code == .permissionFailure)
    }

    static func concurrent(_ error: CKError) -> Bool {
        if error.code == .serverRecordChanged { return true }
        return error.partialErrorsByItemID?.values.contains {
            ($0 as? CKError)?.code == .serverRecordChanged
        } == true
    }

    static func permanentWriteFailure(_ error: Error) -> Bool {
        guard let error = error as? CKError else { return false }
        if error.code == .partialFailure, let errors = error.partialErrorsByItemID?.values {
            let causes = errors.filter { ($0 as? CKError)?.code != .batchRequestFailed }
            return !causes.isEmpty && causes.allSatisfy { permanentWriteFailure($0) }
        }
        return [.limitExceeded, .invalidArguments, .constraintViolation, .assetFileNotFound,
                .assetFileModified].contains(error.code)
    }

    private func unpack(_ record: CKRecord, homeID: UUID) async throws -> ShareServerRecord {
        guard let kind = record.recordID.recordName.split(separator: "-").first,
              record.recordType == "HomeLog" + String(kind),
              record["home"] as? String == homeID.uuidString,
              let deleted = record["deleted"] as? NSNumber else { throw HomeError.invalid }
        var value: ShareValue?
        if !deleted.boolValue {
            guard let data = record["payload"] as? Data else { throw HomeError.invalid }
            value = try JSONDecoder().decode(ShareValue.self, from: data)
            guard value?.key == record.recordID.recordName else { throw HomeError.invalid }
            if case .media(var attachment) = value {
                guard let file = (record["asset"] as? CKAsset)?.fileURL else { throw HomeError.missing }
                attachment.bytes = try await Task.detached(priority: .utility) {
                    try FileAccess.read(file, limit: Backup.mediaLimit)
                }.value
                value = .media(attachment)
            }
        }
        let encoder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: encoder)
        encoder.finishEncoding()
        return ShareServerRecord(value: value, fields: encoder.encodedData, changeTag: record.recordChangeTag)
    }

    private func pack(_ edit: ShareEdit, previous: ShareServerRecord?, zone: CKRecordZone.ID,
                      homeID: UUID, folder: URL) throws -> CKRecord {
        let id = CKRecord.ID(recordName: edit.key, zoneID: zone)
        guard let kind = edit.after?.kind ?? edit.before?.kind else { throw HomeError.invalid }
        let record: CKRecord
        if let previous {
            let decoder = try NSKeyedUnarchiver(forReadingFrom: previous.fields)
            decoder.requiresSecureCoding = true
            defer { decoder.finishDecoding() }
            guard let prior = CKRecord(coder: decoder), prior.recordID == id,
                  prior.recordChangeTag == previous.changeTag else { throw HomeError.invalid }
            record = prior
        } else {
            record = CKRecord(recordType: "HomeLog" + kind, recordID: id)
        }
        let value = edit.after
        record["home"] = homeID.uuidString as CKRecordValue
        record["deleted"] = NSNumber(value: value == nil)
        if kind == "Home" { record["revision"] = UUID().uuidString as CKRecordValue }
        if kind == "Media", value == nil { record["asset"] = nil }
        if case .media(let attachment) = value {
            let file = folder.appendingPathComponent(attachment.id.uuidString)
            record["asset"] = CKAsset(fileURL: file)
        }
        record["payload"] = try value.map { try $0.cloudPayload() as CKRecordValue }
        return record
    }
}
