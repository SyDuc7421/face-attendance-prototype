import XCTest
@testable import FaceCore

/// One face filling the frame; similarity to the template is set by the test.
final class FakeAnalyzer: FaceAnalyzing {
    var faces = 1
    var size: CGFloat = 200
    var sharpness: Float = 100
    var live: Float = 0.9
    var similarity: Float = 0.8

    func analyze(_ image: BGRImage) throws -> FaceAnalysis {
        let face = Face(bbox: CGRect(x: 0, y: 0, width: size, height: size), score: 0.9, kps: [])
        return FaceAnalysis(faces: faces, face: faces == 0 ? nil : face, sharpness: sharpness)
    }
    func liveness(_ image: BGRImage, face: Face) throws -> Float { live }
    func embed(_ image: BGRImage, face: Face) throws -> [Float] {
        [similarity, (1 - similarity * similarity).squareRoot()] + [Float](repeating: 0, count: 510)
    }
}

func testTemplate() -> FaceTemplate {
    var unit = [Float](repeating: 0, count: 512)
    unit[0] = 1
    let data = unit.withUnsafeBufferPointer { Data(buffer: $0) }
    return FaceTemplate(version: 7, model: "w600k_mbf", dim: 512, vectors: [data.base64EncodedString()],
                        matchThreshold: 0.4, livenessThreshold: 0.5, cooldownSec: 300, minFaceSize: 80, minDetScore: 0.6)
}

final class Clock {
    var now = 10_000.0
    var device: DeviceClock {
        DeviceClock(now: { self.now }, monotonic: { self.now - 9000 }, bootID: { "boot" })
    }
}

final class AttendanceTests: XCTestCase {
    let secrets = MemoryStore()
    let analyzer = FakeAnalyzer()
    let clock = Clock()
    let image = BGRImage(width: 1, height: 1, pixels: [0, 0, 0])
    var queue: OfflineQueue!
    var api: APIClient!

    override func setUpWithError() throws {
        queue = try OfflineQueue(dbURL: temporaryDB(), secrets: secrets)
        api = APIClient(baseURL: URL(string: "http://server.test")!, session: StubProtocol.session(), store: secrets)
        StubProtocol.handler = { _, _ in throw URLError(.notConnectedToInternet) }
    }

    func service() -> AttendanceService {
        AttendanceService(api: api, queue: queue, templates: TemplateStore(secrets: secrets),
                          analyzer: analyzer, userCode: "A", clock: clock.device)
    }

    func check(_ service: AttendanceService) async throws -> Outcome {
        try await service.check(frame: image, jpeg: Data([1]))
    }

    func saveTemplate() throws {
        try TemplateStore(secrets: secrets).save(testTemplate(), userCode: "A")
    }

    func testOnlineAnswerWins() async throws {
        StubProtocol.handler = { _, _ in (200, Data(#"{"status":"ok","similarity":0.9}"#.utf8)) }
        let outcome = try await check(service())
        XCTAssertEqual(outcome, .online(ServerResult(status: "ok", similarity: 0.9)))
        XCTAssertEqual(try queue.pending(userCode: "A"), [])
    }

    func testServerErrorDoesNotFallBackToOffline() async throws {
        try saveTemplate()
        StubProtocol.handler = { _, _ in (500, Data()) }
        do {
            _ = try await check(service())
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? APIError, .server(500, ""))
        }
    }

    func testOfflinePassQueuesThenCooldown() async throws {
        try saveTemplate()
        let service = service()
        let first = try await check(service)
        XCTAssertEqual(first, .queued(similarity: 0.8))
        let item = try XCTUnwrap(queue.pending(userCode: "A").first)
        XCTAssertEqual([item.capturedAt, item.monoCaptured], [10_000, 1000])
        XCTAssertEqual([item.bootId, "\(item.modelVersion)"], ["boot", "7"])

        clock.now += 299
        let second = try await check(service)
        XCTAssertEqual(second, .rejected(.cooldown))
        clock.now += 2
        let third = try await check(service)
        XCTAssertEqual(third, .queued(similarity: 0.8))
    }

    func testOfflineRejections() async throws {
        let noTemplate = try await check(service())
        XCTAssertEqual(noTemplate, .rejected(.noTemplate))
        try saveTemplate()
        let cases: [(Reason, (FakeAnalyzer) -> Void)] = [
            (.noFace, { $0.faces = 0 }), (.multipleFaces, { $0.faces = 2 }), (.tooSmall, { $0.size = 79 }),
            (.blurry, { $0.sharpness = 39 }), (.spoof, { $0.live = 0.49 }), (.mismatch, { $0.similarity = 0.39 }),
        ]
        for (reason, change) in cases {
            (analyzer.faces, analyzer.size, analyzer.sharpness, analyzer.live, analyzer.similarity) = (1, 200, 100, 0.9, 0.8)
            change(analyzer)
            let outcome = try await check(service())
            XCTAssertEqual(outcome, .rejected(reason))
        }
        XCTAssertEqual(try queue.pending(userCode: "A"), [])
    }
}
