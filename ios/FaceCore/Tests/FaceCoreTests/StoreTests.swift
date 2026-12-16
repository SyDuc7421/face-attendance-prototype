import XCTest
@testable import FaceCore

final class StoreTests: XCTestCase {
    let frame = Data([0xFF, 0xD8]) + Data("PLAINTEXT-FRAME-MARKER".utf8)

    func testQueueEncryptsFramesAndSurvivesReopen() throws {
        let url = temporaryDB(), secrets = MemoryStore()
        try OfflineQueue(dbURL: url, secrets: secrets).add(pendingItem("1"), frame: frame)

        XCTAssertNil(try Data(contentsOf: url).range(of: Data("PLAINTEXT-FRAME-MARKER".utf8)))
        let reopened = try OfflineQueue(dbURL: url, secrets: secrets)
        XCTAssertEqual(try reopened.pending(userCode: "A"), [pendingItem("1")])
        XCTAssertEqual(try reopened.frame(clientID: "1"), frame)
    }

    func testAnotherUserSeesNothing() throws {
        let queue = try OfflineQueue(dbURL: temporaryDB(), secrets: MemoryStore())
        try queue.add(pendingItem(), frame: frame)
        XCTAssertEqual(try queue.pending(userCode: "B"), [])
        XCTAssertEqual(try queue.history(userCode: "B").count, 0)
    }

    func testCompleteKeepsHistoryAndDropsFrame() throws {
        let queue = try OfflineQueue(dbURL: temporaryDB(), secrets: MemoryStore())
        try queue.add(pendingItem("1", at: 1), frame: frame)
        try queue.add(pendingItem("2", at: 2), frame: frame)

        try queue.complete(clientID: "1", result: BatchResult(clientId: "1", status: "rejected",
                                                              reason: "spoof", suspiciousTime: false))

        XCTAssertEqual(try queue.pending(userCode: "A").map(\.clientId), ["2"])
        let done = try XCTUnwrap(queue.history(userCode: "A").first { $0.item.clientId == "1" })
        XCTAssertEqual([done.status, done.reason], ["rejected", "spoof"])
        XCTAssertThrowsError(try queue.frame(clientID: "1"))

    }

    func testWipeOnlyRemovesThatUsersEntries() throws {
        let queue = try OfflineQueue(dbURL: temporaryDB(), secrets: MemoryStore())
        try queue.add(pendingItem("1", user: "A"), frame: frame)
        try queue.add(pendingItem("2", user: "B"), frame: frame)

        try queue.wipe(userCode: "B")

        XCTAssertEqual(try queue.history(userCode: "B").count, 0)
        XCTAssertEqual(try queue.pending(userCode: "A").map(\.clientId), ["1"])
    }

    func testTemplateStorePerUser() throws {
        let store = TemplateStore(secrets: MemoryStore())
        let vector = [Float](repeating: 0.5, count: 512).withUnsafeBufferPointer { Data(buffer: $0) }
        let template = FaceTemplate(version: 1, model: "w600k_mbf", dim: 512,
                                    vectors: [vector.base64EncodedString()], matchThreshold: 0.4,
                                    livenessThreshold: 0.5, cooldownSec: 300, minFaceSize: 80, minDetScore: 0.6)
        try store.save(template, userCode: "A")
        XCTAssertEqual(store.load(userCode: "A")?.embeddings, [[Float](repeating: 0.5, count: 512)])
        XCTAssertNil(store.load(userCode: "B"))
        try store.clear()
        XCTAssertNil(store.load(userCode: "A"))
    }
}
