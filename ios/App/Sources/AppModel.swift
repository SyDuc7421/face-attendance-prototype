import FaceCore
import SwiftUI

/// Signed-in state and the FaceCore services built for it.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var user: User?
    @Published var needsLogin = false
    @Published var serverURL: String

    let secrets = KeychainStore()
    let templates: TemplateStore
    let queue: OfflineQueue
    let pipeline: FacePipeline

    private(set) var api: APIClient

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
            pipeline = try FacePipeline(modelDir: Bundle.main.resourceURL!, useCoreML: true)
        } catch {
            fatalError("Không khởi động được: \(error)")    // broken install: models or storage missing
        }
    }

    func signIn(code: String, name: String?, password: String) async throws {
        guard let url = URL(string: serverURL), url.host != nil else { throw APIError.server(0, "Địa chỉ server không hợp lệ") }
        api = APIClient(baseURL: url, store: secrets)
        UserDefaults.standard.set(serverURL, forKey: "serverURL")
        let session = if let name {
            try await api.signup(code: code, name: name, password: password)
        } else {
            try await api.login(code: code, password: password)
        }
        save(session.user)
        needsLogin = false
        await refreshTemplate()
    }

    /// Fetches the user's own template so offline check-in works; keeps the old one if unreachable.
    func refreshTemplate() async {
        guard let user else { return }
        do {
            try templates.save(await api.template(), userCode: user.code)
            save(User(id: user.id, code: user.code, name: user.name, hasTemplate: true))
        } catch APIError.noTemplate {
            try? templates.clear()
            save(User(id: user.id, code: user.code, name: user.name, hasTemplate: false))
        } catch APIError.unauthorized {
            needsLogin = true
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
    }

    var waiting: Int {
        user.flatMap { try? queue.pending(userCode: $0.code).count } ?? 0
    }

    private func save(_ user: User?) {
        self.user = user
        UserDefaults.standard.set(user.flatMap { try? JSONEncoder().encode($0) }, forKey: "user")
    }
}
