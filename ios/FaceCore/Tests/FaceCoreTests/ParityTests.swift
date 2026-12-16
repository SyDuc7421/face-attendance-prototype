import XCTest
@testable import FaceCore

/// Compares the on-device pipeline with server/export_fixtures.py (ONNX Runtime on Python).
final class ParityTests: XCTestCase {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let models = repo.appendingPathComponent("models")
    static let fixtures = repo.appendingPathComponent("ios/fixtures")

    struct Expected: Decodable {
        let file: String
        let bbox: [Double]
        let kps: [[Double]]
        let embedding: [Float]
        let liveness: Float
    }

    func testBlackImageHasNoFace() throws {
        let pipeline = try FacePipeline(modelDir: Self.models, useCoreML: false)
        let black = BGRImage(width: 640, height: 480, pixels: [UInt8](repeating: 0, count: 640 * 480 * 3))
        let result = try pipeline.analyze(black)
        XCTAssertEqual(result.faces, 0)
        XCTAssertNil(result.face)
    }

    func testMatchesPythonOnCPU() throws { try assertParity(useCoreML: false) }

    func testMatchesPythonWithCoreML() throws { try assertParity(useCoreML: true) }

    private func assertParity(useCoreML: Bool) throws {
        guard let data = try? Data(contentsOf: Self.fixtures.appendingPathComponent("expected.json")) else {
            throw XCTSkip("Put face PNGs in ios/fixtures/faces/ and run .venv/bin/python server/export_fixtures.py")
        }
        let expected = try JSONDecoder().decode([Expected].self, from: data)
        XCTAssertGreaterThanOrEqual(expected.count, 5)
        let pipeline = try FacePipeline(modelDir: Self.models, useCoreML: useCoreML)
        for item in expected {
            let image = try BGRImage(contentsOf: Self.fixtures.appendingPathComponent("faces/\(item.file)"))
            let face = try XCTUnwrap(pipeline.analyze(image).face, item.file)
            for (point, reference) in zip(face.kps, item.kps) {
                XCTAssertLessThanOrEqual(hypot(point.x - reference[0], point.y - reference[1]), 2, item.file)
            }
            let embedding = try pipeline.embed(image, face: face)
            XCTAssertEqual(embedding.count, 512)
            let cosine = zip(embedding, item.embedding).reduce(0) { $0 + $1.0 * $1.1 }
            XCTAssertGreaterThan(cosine, 0.99, item.file)
            XCTAssertEqual(try pipeline.liveness(image, face: face), item.liveness, accuracy: 0.05, item.file)
            print("parity \(item.file) coreML=\(useCoreML) cosine=\(cosine)")
        }
    }
}
