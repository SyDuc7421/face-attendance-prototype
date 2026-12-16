import XCTest
@testable import FaceCore

final class APIClientTests: XCTestCase {
    let secrets = MemoryStore()
    lazy var api = APIClient(baseURL: URL(string: "http://server.test")!, session: StubProtocol.session(),
                             store: secrets)

    func json(_ text: String) -> Data { Data(text.utf8) }

    func assertThrows(_ expected: APIError, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("expected \(expected)")
        } catch {
            XCTAssertEqual(error as? APIError, expected)
        }
    }

    func testLoginStoresTokenAndSendsIt() async throws {
        StubProtocol.handler = { request, body in
            if request.url!.path == "/api/auth/login" {
                XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("p%26w"))
                return (200, self.json(#"{"token":"T","user":{"id":1,"code":"a","name":"An","has_template":true}}"#))
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer T")
            return (200, self.json(#"{"status":"ok","liveness":0.9,"similarity":0.8,"name":"An"}"#))
        }
        let session = try await api.login(code: "a", password: "p&w")
        XCTAssertEqual(session.user, User(id: 1, code: "a", name: "An", hasTemplate: true))
        let result = try await api.attendance(frame: Data([1]))
        XCTAssertEqual(result.status, "ok")
    }

    func testErrorMapping() async {
        StubProtocol.handler = { _, _ in (401, self.json(#"{"detail":"x"}"#)) }
        await assertThrows(.unauthorized) { _ = try await self.api.template() }
        StubProtocol.handler = { _, _ in throw URLError(.notConnectedToInternet) }
        await assertThrows(.offline) { _ = try await self.api.template() }
        StubProtocol.handler = { _, _ in (404, self.json(#"{"detail":"no_template"}"#)) }
        await assertThrows(.noTemplate) { _ = try await self.api.template() }
        StubProtocol.handler = { _, _ in (500, self.json("boom")) }
        await assertThrows(.server(500, "boom")) { _ = try await self.api.template() }
    }

    func testBrokenGatewayOrCaptivePortalCountsAsOffline() async {
        for status in [502, 503, 504] {
            StubProtocol.handler = { _, _ in (status, self.json("Bad Gateway")) }
            await assertThrows(.offline) { _ = try await self.api.attendance(frame: Data([1])) }
        }
        StubProtocol.handler = { _, _ in (200, self.json("<html>Sign in to Wi-Fi</html>")) }
        await assertThrows(.offline) { _ = try await self.api.attendance(frame: Data([1])) }
        // signing in must still show what the server says
        StubProtocol.handler = { _, _ in (503, self.json(#"{"detail":"no secret"}"#)) }
        await assertThrows(.server(503, "no secret")) { _ = try await self.api.login(code: "a", password: "b") }
    }

    func testCancelledRequestIsNotOffline() async {
        StubProtocol.handler = { _, _ in throw URLError(.cancelled) }
        do {
            _ = try await api.attendance(frame: Data([1]))
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testBatchNamesFramesByClientID() async throws {
        StubProtocol.handler = { _, body in
            let text = String(decoding: body, as: UTF8.self)
            XCTAssertTrue(text.contains(#"name="frames"; filename="abc""#))
            XCTAssertTrue(text.contains(#""client_id":"abc""#))
            XCTAssertTrue(text.contains(#""mono_sent":7"#))
            return (200, self.json(#"{"results":[{"client_id":"abc","status":"accepted","reason":null,"suspicious_time":false}]}"#))
        }
        let request = BatchRequest(sentAt: 1, monoSent: 7, bootId: "b", items: [pendingItem("abc")])
        let results = try await api.batch(request, frames: ["abc": Data([1, 2])])
        XCTAssertEqual(results, [BatchResult(clientId: "abc", status: "accepted", reason: nil, suspiciousTime: false)])
    }
}
