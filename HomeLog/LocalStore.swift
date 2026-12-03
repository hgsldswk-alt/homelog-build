import CryptoKit
import Darwin
import Foundation

struct InviteProgress: Codable, Equatable {
    let metadata: Data
    var account: String?
    var accepted: ShareBinding?
}

struct ShareRecovery: Codable, Equatable, Identifiable {
    var id = UUID()
    let account: String
    let owner: String
    let house: ShareHouse
    var drafts: [ShareBatch]
    var pendingIDs: Set<UUID>? = nil

    func localCopy(of batch: ShareBatch) throws -> Archive {
        let home = ShareValue.home(house)
        var values = batch.dependencies ?? [:]
        values[home.key] = home
        batch.apply(to: &values)
        let used = Set(values.values.flatMap(\.dependencyKeys))
        values = values.filter { $0.value.kind != "Media" || used.contains($0.key) }
        return try Archive.sharedFragment(values, homeID: house.id).detachedCopy(selectedHome: house.id).archive
    }
}

struct AppData: Codable {
    var archive: Archive
    var selectedHome: UUID?
    var firstPaywallShown = false
    var notifications = false
    var sampled: Set<PremiumFeature> = []
    var reviewVersion: String?
    var reviewUse: [UUID: CivilDay]? = nil
    var shares: [UUID: ShareBinding]? = nil
    var inviteDrafts: [String: Data]? = nil
    var invitations: [String: InviteProgress]? = nil
    var sharedReminders: Set<UUID>? = nil
    var deferredReminderTasks: [UUID: Set<UUID>]? = nil
    var localShareDrafts: [UUID: [ShareBatch]]? = nil
    var shareRecovery: [ShareRecovery]? = nil
    var nearbyPairs: [NearbyPair]? = nil

    var ownHomeCount: Int {
        archive.houses.filter { shares?[$0.id]?.role != .editor && shares?[$0.id]?.role != .viewer }.count
    }

    mutating func importInvitation(_ key: String, binding: ShareBinding, snapshot: [String: ShareValue]?) throws {
        if let snapshot {
            try archive.replaceSharedHome(binding.homeID, with: snapshot)
            if shares == nil { shares = [:] }
            shares?[binding.homeID] = binding
            if binding.role == .editor {
                shareRecovery?.removeAll {
                    $0.account == binding.account && $0.owner == binding.owner && $0.house.id == binding.homeID
                }
            }
        }
        invitations?[key] = nil
        selectedHome = binding.homeID
    }
}

final class LocalStore {
    typealias BlobIndex = [UUID: [(Data, String)]]

    struct PreparedSave {
        let folder: URL
        let index: BlobIndex
        let used: Set<String>

        func discard() { try? FileManager.default.removeItem(at: folder) }
    }

    let directory: URL
    private(set) var knownBlobs: BlobIndex = [:]
    private var file: URL { directory.appendingPathComponent("homelog.json") }
    private var blobs: URL { directory.appendingPathComponent("attachments", isDirectory: true) }
    private static let protection: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    init(directory: URL) { self.directory = directory }

    static func isOutOfSpace(_ error: Error) -> Bool {
        let failure = error as NSError
        return (failure.domain == NSCocoaErrorDomain && failure.code == CocoaError.fileWriteOutOfSpace.rawValue)
            || (failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOSPC))
    }

    func load() throws -> AppData? {
        if let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent.hasPrefix(".save-") {
                try? FileManager.default.removeItem(at: entry)
            }
        }
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let failure as CocoaError where failure.code == .fileReadNoSuchFile { return nil }
        let decoder = JSONDecoder()
        var reads: [String: Data] = [:]
        var loaded: [UUID: [(Data, String)]] = [:]
        decoder.userInfo[Media.storageKey] = { (blob: String, id: UUID) throws -> Data in
            guard blob.utf8.count == 64, blob.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { throw HomeError.invalid }
            let bytes: Data
            if let existing = reads[blob] {
                bytes = existing
            } else {
                let file = self.blobs.appendingPathComponent(blob)
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard (1...Backup.mediaLimit).contains(size) else { throw HomeError.invalid }
                bytes = try Data(contentsOf: file, options: .alwaysMapped)
                reads[blob] = bytes
            }
            if loaded[id]?.contains(where: { $0.1 == blob }) != true {
                loaded[id, default: []].append((bytes, blob))
            }
            return bytes
        }
        let state = try decoder.decode(AppData.self, from: data)
        try state.archive.validateLocalStorage()
        knownBlobs = loaded
        if state.archive.media.contains(where: { loaded[$0.id] == nil }) { try? save(state) }
        return state
    }

    func save(_ state: AppData) throws {
        let prepared = try prepare(state, known: knownBlobs)
        defer { prepared.discard() }
        try commit(prepared)
    }

    func prepare(_ state: AppData, known: BlobIndex) throws -> PreparedSave {
        let manager = FileManager.default
        let folder = directory.appendingPathComponent(".save-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        var used: Set<String> = []
        var next: BlobIndex = [:]
        encoder.userInfo[Media.storageKey] = { (media: Media) throws -> String in
            try Task.checkCancellation()
            let candidates = (next[media.id] ?? []) + (known[media.id] ?? [])
            let digest = candidates.first { $0.0 == media.bytes }?.1
                ?? SHA256.hash(data: media.bytes).map { String(format: "%02x", $0) }.joined()
            if used.insert(digest).inserted, !manager.fileExists(atPath: self.blobs.appendingPathComponent(digest).path) {
                try media.bytes.write(to: folder.appendingPathComponent(digest), options: Self.protection)
            }
            if next[media.id]?.contains(where: { $0.1 == digest }) != true {
                next[media.id, default: []].append((media.bytes, digest))
            }
            return digest
        }
        do {
            try encoder.encode(state).write(to: folder.appendingPathComponent(file.lastPathComponent), options: Self.protection)
            return PreparedSave(folder: folder, index: next, used: used)
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }

    func commit(_ prepared: PreparedSave) throws {
        let manager = FileManager.default
        if !prepared.used.isEmpty { try manager.createDirectory(at: blobs, withIntermediateDirectories: true) }
        for digest in prepared.used {
            let destination = blobs.appendingPathComponent(digest)
            if !manager.fileExists(atPath: destination.path) {
                try manager.moveItem(at: prepared.folder.appendingPathComponent(digest), to: destination)
            }
        }
        let staged = prepared.folder.appendingPathComponent(file.lastPathComponent)
        guard rename(staged.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if let files = try? manager.contentsOfDirectory(at: blobs, includingPropertiesForKeys: nil) {
            for blob in files where !prepared.used.contains(blob.lastPathComponent) { try? manager.removeItem(at: blob) }
        }
        knownBlobs = prepared.index
    }
}
