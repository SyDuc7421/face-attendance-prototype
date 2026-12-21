import XCTest
@testable import FaceCore

final class SyncTests: XCTestCase {
    let secrets = MemoryStore()
    var queue: OfflineQueue!
    var sync: SyncService!
    var batches: [[String]] = []
    let queueURL = temporaryDB()
    var api: APIClient!

    override func setUpWithError() throws {
        queue = try OfflineQueue(dbURL: queueURL, secrets: secrets)
        api = APIClient(baseURL: URL(string: "http://server.test")!, session: StubProtocol.session(), store: secrets)
        sync = SyncService(api: api, queue: queue, userCode: "A", clock: Clock().device)
    }

    func fill(_ count: Int) throws {
        for i in 0..<count {
            try queue.add(pendingItem(String(format: "id%03d", i), at: Double(i)), frame: Data([1]))
        }
    }

    /// Accepts every client_id in the request except the ones in `skip`.
    func serve(skip: Set<String> = [], failOnBatch: Int? = nil, status: Int = 200) {
        StubProtocol.handler = { _, body in
            let text = String(decoding: body, as: UTF8.self)
            let ids = text.matches(of: #/filename="(id\d+)"/#).map { String($0.output.1) }
            self.batches.append(ids)
            if self.batches.count == failOnBatch { throw URLError(.networkConnectionLost) }
            let results = ids.filter { !skip.contains($0) }.map {
                #"{"client_id":"\#($0)","status":"accepted","reason":null,"suspicious_time":false}"#
            }
            return (status, Data(#"{"results":[\#(results.joined(separator: ","))]}"#.utf8))
        }
    }

    func remaining() throws -> Int { try queue.pending(userCode: "A").count }

    func testSendsInBatchesOf20() async throws {
        try fill(45)
        serve()
        let report = await sync.syncNow()
        XCTAssertEqual(batches.map(\.count), [20, 20, 5])
        XCTAssertEqual([report.sent, report.remaining], [45, 0])
        XCTAssertEqual(try remaining(), 0)
    }

    func testKeepsQueueWhenPasswordChangeIsRequired() async throws {
        try fill(3)
        StubProtocol.handler = { _, _ in (403, Data(#"{"detail":"password_change_required"}"#.utf8)) }
        let report = await sync.syncNow()
        XCTAssertFalse(report.needsLogin)
        XCTAssertTrue(report.passwordChangeRequired)
        XCTAssertNil(report.error)
        XCTAssertEqual([report.sent, report.remaining], [0, 3])
        XCTAssertEqual(try remaining(), 3)
    }

    func testUnreadableEntriesAreReportedAndKept() async throws {
        try fill(2)
        try secrets.set(Data(repeating: 1, count: 32), "queue-key")     // e.g. restored onto a new phone
        queue = try OfflineQueue(dbURL: queueURL, secrets: secrets)
        try queue.add(pendingItem("id100", at: 100), frame: Data([1]))
        sync = SyncService(api: api, queue: queue, userCode: "A", clock: Clock().device)
        serve()

        let report = await sync.syncNow()

        XCTAssertEqual(batches, [["id100"]])
        XCTAssertEqual([report.sent, report.unreadable, report.remaining], [1, 2, 2])
    }

    func testUnansweredEntryStaysQueued() async throws {
        try fill(3)
        serve(skip: ["id001"])
        _ = await sync.syncNow()
        XCTAssertEqual(try queue.pending(userCode: "A").map(\.clientId), ["id001"])
    }

    func testNetworkLossKeepsTheRest() async throws {
        try fill(45)
        serve(failOnBatch: 2)
        let report = await sync.syncNow()
        XCTAssertTrue(report.offline)
        XCTAssertEqual(try remaining(), 25)
    }

    func testExpiredTokenKeepsQueueAndAsksToSignIn() async throws {
        try fill(3)
        serve(status: 401)
        let report = await sync.syncNow()
        XCTAssertTrue(report.needsLogin)
        XCTAssertEqual(try remaining(), 3)
    }

    func testConcurrentSyncsSendOnce() async throws {
        try fill(3)
        serve()
        async let first = sync.syncNow()
        async let second = sync.syncNow()
        _ = await (first, second)
        XCTAssertEqual(batches.count, 1)
    }
}
