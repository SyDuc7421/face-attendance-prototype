import Foundation

public struct SyncReport: Equatable {
    public var sent = 0
    public var remaining = 0
    public var unreadable = 0       // frame cannot be decrypted on this device; kept, never sent
    public var needsLogin = false
    public var passwordChangeRequired = false
    public var offline = false
    public var error: String?
}

/// Sends the signed-in user's queued entries. An entry leaves the queue only with the server's answer for it.
public actor SyncService {
    private static let batchSize = 20

    private let api: APIClient
    private let queue: OfflineQueue
    private let userCode: String
    private let clock: DeviceClock
    private var running: Task<SyncReport, Never>?

    public init(api: APIClient, queue: OfflineQueue, userCode: String, clock: DeviceClock = .system) {
        (self.api, self.queue, self.userCode, self.clock) = (api, queue, userCode, clock)
    }

    /// Callers that arrive while a sync is running wait for that one.
    public func syncNow() async -> SyncReport {
        if let running { return await running.value }
        let task = Task { await send() }
        running = task
        let report = await task.value
        running = nil
        return report
    }

    private func send() async -> SyncReport {
        var report = SyncReport()
        do {
            let pending = try queue.pending(userCode: userCode)
            for start in stride(from: 0, to: pending.count, by: Self.batchSize) {
                var frames: [String: Data] = [:]
                let items = pending[start..<min(start + Self.batchSize, pending.count)].filter { item in
                    frames[item.clientId] = try? queue.frame(clientID: item.clientId)
                    if frames[item.clientId] == nil { report.unreadable += 1 }
                    return frames[item.clientId] != nil
                }
                if items.isEmpty { continue }
                let request = BatchRequest(sentAt: clock.now(), monoSent: clock.monotonic(),
                                           bootId: clock.bootID(), items: items)
                for result in try await api.batch(request, frames: frames) where frames[result.clientId] != nil {
                    try queue.complete(clientID: result.clientId, result: result)
                    report.sent += 1
                }
            }
        } catch APIError.unauthorized {
            report.needsLogin = true
        } catch APIError.passwordChangeRequired {
            report.passwordChangeRequired = true
        } catch APIError.offline {
            report.offline = true
        } catch {
            report.error = "\(error)"
        }
        report.remaining = (try? queue.pending(userCode: userCode).count) ?? 0
        return report
    }
}
