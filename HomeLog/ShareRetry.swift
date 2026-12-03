import CloudKit
import Foundation

struct ShareRetry {
    enum Key: Hashable {
        case account, subscription, invitation(String), home(UUID)
    }

    struct Unavailable: Error {}
    struct InvitationNotReady: Error {}

    private struct Attempt {
        let count: Int
        let next: Date
    }

    private var attempts: [Key: Attempt] = [:]

    func ready(_ key: Key, now: Date = Date()) -> Bool {
        attempts[key].map { $0.next <= now } ?? true
    }

    func next(for keys: Set<Key>) -> Date? {
        keys.compactMap { attempts[$0]?.next }.min()
    }

    mutating func clear(_ key: Key) { attempts[key] = nil }

    @discardableResult
    mutating func failed(_ key: Key, error: Error, now: Date = Date(),
                         jitter: Double = Double.random(in: 0.8...1.2)) -> Bool {
        let server: Double?
        if error is Unavailable || error is InvitationNotReady {
            server = nil
        } else if let failure = error as? CKError {
            let retryable: Set<CKError.Code> = [.networkUnavailable, .networkFailure, .serviceUnavailable,
                .requestRateLimited, .zoneBusy, .serverRecordChanged, .accountTemporarilyUnavailable,
                .serverResponseLost, .internalError]
            if failure.code == .partialFailure,
               let errors = failure.partialErrorsByItemID?.values {
                let partial = errors.compactMap { $0 as? CKError }.filter { retryable.contains($0.code) }
                guard !partial.isEmpty else { clear(key); return false }
                server = partial.compactMap(Self.serverDelay).max()
            } else {
                guard retryable.contains(failure.code) else { clear(key); return false }
                server = Self.serverDelay(failure)
            }
        } else {
            clear(key)
            return false
        }
        let count = min((attempts[key]?.count ?? 0) + 1, 8)
        let seconds = max(server ?? 0, min(300, pow(2, Double(count)) * jitter))
        attempts[key] = Attempt(count: count, next: now.addingTimeInterval(seconds))
        return true
    }

    private static func serverDelay(_ error: CKError) -> Double? {
        let delay = error.retryAfterSeconds ?? (error.userInfo[CKErrorRetryAfterKey] as? NSNumber)?.doubleValue
        return delay.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
}

enum SharePushResult: Equatable {
    case newData, noData, failed

    init(changed: Bool, failed: Bool) {
        self = failed ? .failed : changed ? .newData : .noData
    }
}

@MainActor
final class SharePushCompletion {
    private var continuation: CheckedContinuation<SharePushResult, Never>?
    private var deadline: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<SharePushResult, Never>) { self.continuation = continuation }

    func finish(_ result: SharePushResult) {
        deadline?.cancel()
        deadline = nil
        continuation?.resume(returning: result)
        continuation = nil
    }

    static func run(window: Duration, work: @escaping @MainActor () async -> SharePushResult) async -> SharePushResult {
        await withCheckedContinuation { continuation in
            let result = SharePushCompletion(continuation)
            let worker = Task { result.finish(await work()) }
            result.deadline = Task {
                do { try await Task.sleep(for: window) } catch { return }
                worker.cancel()
                result.finish(.failed)
            }
        }
    }
}
