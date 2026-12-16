import Foundation

/// Holds the signed-in user's own face template, and nobody else's.
public struct TemplateStore {
    private let secrets: SecretStore
    private struct Saved: Codable { let userCode: String; let template: FaceTemplate }

    public init(secrets: SecretStore) { self.secrets = secrets }

    public func save(_ template: FaceTemplate, userCode: String) throws {
        try secrets.set(JSONEncoder().encode(Saved(userCode: userCode, template: template)), "template")
    }

    public func load(userCode: String) -> FaceTemplate? {
        guard let data = secrets.get("template"), let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.userCode == userCode else { return nil }
        return saved.template
    }

    public func clear() throws { try secrets.set(nil, "template") }
}
