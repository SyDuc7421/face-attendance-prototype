import FaceCore
import SwiftUI

/// Signed-in state and the FaceCore services built for it.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var user: User?
    @Published var needsLogin = false
    @Published var serverURL: String
    @Published private(set) var pendingCount = 0
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var syncMessage = ""
    /// A network path exists and the last request reached the server.
    var online: Bool { hasNetwork && serverReachable }
    @Published private var hasNetwork = true
    @Published private var serverReachable = true

    let secrets = KeychainStore()
    let templates: TemplateStore
    let queue: OfflineQueue
    /// Loaded off the main thread: Core ML compiles the models, which would freeze the UI.
    let pipeline = Task.detached(priority: .userInitiated) {
        do {
            return try FacePipeline(modelDir: Bundle.main.resourceURL!, useCoreML: true)
        } catch {
            fatalError("Could not start: \(error)")    // broken install: models missing
        }
    }

    private(set) var api: APIClient
    private var services: (user: String, attendance: AttendanceService, sync: SyncService)?
    private let connectivity = Connectivity()

    init() {
        let defaults = UserDefaults.standard
        let url = defaults.string(forKey: "serverURL") ?? "http://"
        serverURL = url
        templates = TemplateStore(secrets: secrets)
        api = APIClient(baseURL: URL(string: url) ?? URL(string: "http://localhost:8000")!, store: secrets)
        user = defaults.data(forKey: "user").flatMap { try? JSONDecoder().decode(User.self, from: $0) }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            queue = try OfflineQueue(dbURL: support.appendingPathComponent("queue.sqlite"), secrets: secrets)
        } catch {
            fatalError("Could not start: \(error)")    // broken install: storage missing
        }
        reload()
        connectivity.start { [weak self] available in
            Task { @MainActor in
                self?.hasNetwork = available
                if available { await self?.refresh() }
            }
        }
    }

    /// The password was set by an admin: nothing else works until the user picks their own.
    var mustChangePassword: Bool { user?.mustChangePassword == true }

    func signIn(code: String, password: String) async throws {
        guard let url = URL(string: serverURL), url.host != nil else { throw APIError.server(0, "Invalid server address") }
        api = APIClient(baseURL: url, store: secrets)
        services = nil
        UserDefaults.standard.set(serverURL, forKey: "serverURL")
        let session = try await api.login(code: code, password: password)
        if templates.load(userCode: session.user.code) == nil { try? templates.clear() }   // never keep another person's
        save(session.user)
        needsLogin = false
        await refresh()
    }

    /// Ends the account's other sessions; this device keeps the new token.
    func changePassword(old: String, new: String) async throws {
        let session = try await api.changePassword(old: old, new: new)
        save(session.user)
        await refresh()
    }

    /// A call answered that the password must be changed first (e.g. an admin reset it).
    func requirePasswordChange() {
        guard let user else { return }
        save(User(id: user.id, code: user.code, name: user.name, hasTemplate: user.hasTemplate, mustChangePassword: true))
    }

    /// On launch, on returning to the foreground and when the network comes back.
    func refresh() async {
        await refreshTemplate()
        await sync()
    }

    func checkIn(_ frame: CGImage) async throws -> Outcome {
        let services = try currentServices(await pipeline.value)
        let outcome = try await services.attendance.check(frame: BGRImage(cgImage: frame), jpeg: frame.jpeg)
        switch outcome {
        case .online:
            serverReachable = true
            Task { await retryPending() }
        case .queued:
            serverReachable = false
            BackgroundSync.schedule()
        case .rejected: break
        }
        reload()
        return outcome
    }

    func sync() async {
        let pipeline = await pipeline.value
        guard !needsLogin, !mustChangePassword, let services = try? currentServices(pipeline) else { return }
        let report = await services.sync.syncNow()
        if report.needsLogin { needsLogin = true }
        if report.passwordChangeRequired { requirePasswordChange() }
        if report.sent > 0 || report.offline { serverReachable = !report.offline }
        syncMessage = report.unreadable > 0
            ? "\(report.unreadable) check-in(s) cannot be read on this device (restored from a backup?) and cannot be sent."
            : report.error ?? ""
        reload()
    }

    /// The network path does not change when only the server comes back, so also retry from here.
    func retryPending() async {
        if pendingCount > 0 { await sync() }
    }

    func reload() {
        history = user.flatMap { try? queue.history(userCode: $0.code).reversed() } ?? []
        pendingCount = history.filter { $0.status == nil }.count
    }

    private func currentServices(_ pipeline: FacePipeline) throws -> (user: String, attendance: AttendanceService, sync: SyncService) {
        guard let user else { throw APIError.unauthorized }
        if let services, services.user == user.code { return services }
        let made = (user.code,
                    AttendanceService(api: api, queue: queue, templates: templates, analyzer: pipeline,
                                      userCode: user.code),
                    SyncService(api: api, queue: queue, userCode: user.code))
        services = made
        return made
    }

    /// Fetches the user's own template so offline check-in works; keeps the old one if unreachable.
    func refreshTemplate() async {
        guard let user else { return }
        do {
            let template = try await api.template()
            serverReachable = true
            try templates.save(template, userCode: user.code)
            save(User(id: user.id, code: user.code, name: user.name, hasTemplate: true, mustChangePassword: false))
        } catch APIError.noTemplate {
            try? templates.clear()
            save(User(id: user.id, code: user.code, name: user.name, hasTemplate: false, mustChangePassword: false))
        } catch APIError.passwordChangeRequired {
            requirePasswordChange()
        } catch APIError.unauthorized {
            needsLogin = true
        } catch APIError.offline {
            serverReachable = false
        } catch {}
    }

    /// Erases this user's token, template and queued entries. Ask first if entries are still waiting.
    func signOut() {
        guard let user else { return }
        try? queue.wipe(userCode: user.code)
        try? templates.clear()
        try? secrets.set(nil, "token")
        save(nil)
        needsLogin = false
        services = nil
        reload()
    }

    private func save(_ user: User?) {
        self.user = user
        UserDefaults.standard.set(user.flatMap { try? JSONEncoder().encode($0) }, forKey: "user")
    }
}
