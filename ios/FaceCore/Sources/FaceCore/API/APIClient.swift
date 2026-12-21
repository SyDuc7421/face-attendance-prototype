import Foundation

public enum APIError: Error, Equatable {
    case unauthorized
    case offline
    case noTemplate
    case passwordChangeRequired
    case server(Int, String)
}

private struct Failure: Decodable { let detail: String }

public actor APIClient {
    private let baseURL: URL
    private let session: URLSession
    private let store: SecretStore

    public init(baseURL: URL, session: URLSession = .shared, store: SecretStore) {
        (self.baseURL, self.session, self.store) = (baseURL, session, store)
    }

    /// Ends the account's other sessions; the returned session replaces this device's token.
    public func changePassword(old: String, new: String) async throws -> Session {
        try await signIn("api/me/password", ["old_password": old, "new_password": new])
    }

    public func login(code: String, password: String) async throws -> Session {
        try await signIn("api/auth/login", ["code": code, "password": password])
    }

    public func enroll(frames: [Data]) async throws -> EnrollResult {
        var form = Multipart()
        for (index, frame) in frames.enumerated() { form.file("files", "shot\(index).jpg", frame) }
        return try await send("api/me/enroll", body: form, timeout: 60)
    }

    public func template() async throws -> FaceTemplate {
        try await send("api/me/template")
    }

    public func attendance(frame: Data) async throws -> ServerResult {
        var form = Multipart()
        form.file("file", "frame.jpg", frame)
        // short timeout: a weak network should fall back to the offline path quickly
        return try await send("api/me/attendance", body: form, timeout: 10)
    }

    public func batch(_ request: BatchRequest, frames: [String: Data]) async throws -> [BatchResult] {
        struct Response: Decodable { let results: [BatchResult] }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var form = Multipart()
        form.field("items", String(decoding: try encoder.encode(request), as: UTF8.self))
        for item in request.items {
            if let frame = frames[item.clientId] { form.file("frames", item.clientId, frame) }
        }
        let response: Response = try await send("api/me/attendance/batch", body: form, timeout: 60)
        return response.results
    }

    private func signIn(_ path: String, _ fields: [String: String]) async throws -> Session {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed)!)" }
            .joined(separator: "&")
        let result: Session = try await perform(path, method: "POST", body: Data(body.utf8),
                                                contentType: "application/x-www-form-urlencoded", timeout: 15)
        try store.set(Data(result.token.utf8), "token")
        return result
    }

    private func send<T: Decodable>(_ path: String, body: Multipart? = nil, timeout: TimeInterval = 15) async throws -> T {
        try await perform(path, method: body == nil ? "GET" : "POST", body: body?.data,
                          contentType: body?.contentType, timeout: timeout)
    }

    private func perform<T: Decodable>(_ path: String, method: String, body: Data?, contentType: String?,
                                       timeout: TimeInterval) async throws -> T {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        let sentToken = store.get("token")
        if let sentToken {
            request.setValue("Bearer \(String(decoding: sentToken, as: UTF8.self))", forHTTPHeaderField: "Authorization")
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw APIError.offline
        }
        let status = (response as! HTTPURLResponse).statusCode
        guard status == 200 else {
            let detail = (try? JSONDecoder().decode(Failure.self, from: data))?.detail
                ?? String(decoding: data, as: UTF8.self)
            if status == 401 {
                if sentToken != nil, store.get("token") != sentToken {
                    return try await perform(path, method: method, body: body, contentType: contentType, timeout: timeout)
                }
                throw APIError.unauthorized
            }
            if status == 404 && detail == "no_template" { throw APIError.noTemplate }
            if status == 403 && detail == "password_change_required" { throw APIError.passwordChangeRequired }
            // a proxy without its backend is as good as no network, except while signing in
            if (502...504).contains(status) && !path.hasPrefix("api/auth/") { throw APIError.offline }
            throw APIError.server(status, detail)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.offline      // e.g. a captive portal answering 200 with its own page
        }
    }
}

private struct Multipart {
    private let boundary = "facecore-\(UUID().uuidString)"
    private var body = Data()

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }
    var data: Data { body + Data("--\(boundary)--\r\n".utf8) }

    mutating func field(_ name: String, _ value: String) {
        part("name=\"\(name)\"", Data(value.utf8))
    }

    mutating func file(_ name: String, _ filename: String, _ content: Data) {
        part("name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: image/jpeg", content)
    }

    private mutating func part(_ disposition: String, _ content: Data) {
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; \(disposition)\r\n\r\n".utf8)
        body += content
        body += Data("\r\n".utf8)
    }
}
