import BackgroundTasks
import Network

/// Reports when a network path appears or disappears.
final class Connectivity {
    private let monitor = NWPathMonitor()

    func start(_ changed: @escaping @Sendable (Bool) -> Void) {
        monitor.pathUpdateHandler = { changed($0.status == .satisfied) }
        monitor.start(queue: DispatchQueue(label: "connectivity"))
    }
}

enum BackgroundSync {
    static let identifier = "local.faceattendance.sync"

    /// iOS decides when (or whether) this actually runs; opening the app always syncs too.
    static func schedule() {
        try? BGTaskScheduler.shared.submit(BGAppRefreshTaskRequest(identifier: identifier))
    }
}
