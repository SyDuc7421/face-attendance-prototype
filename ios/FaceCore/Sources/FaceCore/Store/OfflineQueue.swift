import CryptoKit
import Foundation
import SQLite3

public struct HistoryEntry {
    public let item: PendingAttendance
    public let status: String?      // nil while still waiting to be sent
    public let reason: String?
}

/// Offline attendances in SQLite; face frames are AES-GCM encrypted with a key kept in the SecretStore.
public final class OfflineQueue: @unchecked Sendable {
    public struct StoreError: Error { let message: String }

    private var db: OpaquePointer?
    private let key: SymmetricKey
    private let lock = NSLock()

    public init(dbURL: URL, secrets: SecretStore) throws {
        if let saved = secrets.get("queue-key") {
            key = SymmetricKey(data: saved)
        } else {
            key = SymmetricKey(size: .bits256)
            try secrets.set(key.withUnsafeBytes { Data($0) }, "queue-key")
        }
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK else { throw StoreError(message: "cannot open queue") }
        try run("""
            CREATE TABLE IF NOT EXISTS queue(client_id TEXT PRIMARY KEY, user_code TEXT NOT NULL,
                captured_at REAL NOT NULL, item BLOB NOT NULL, frame BLOB, status TEXT, reason TEXT)
            """)
    }

    deinit { sqlite3_close(db) }

    public func add(_ item: PendingAttendance, frame: Data) throws {
        let sealed = try AES.GCM.seal(frame, using: key).combined!
        try run("INSERT INTO queue(client_id,user_code,captured_at,item,frame) VALUES(?,?,?,?,?)",
                [item.clientId, item.userCode, item.capturedAt, try JSONEncoder().encode(item), sealed])
    }

    public func pending(userCode: String) throws -> [PendingAttendance] {
        try history(userCode: userCode).filter { $0.status == nil }.map(\.item)
    }

    /// Everything recorded for this user, oldest first.
    public func history(userCode: String) throws -> [HistoryEntry] {
        try run("SELECT item, status, reason FROM queue WHERE user_code=? ORDER BY captured_at", [userCode]) { row in
            HistoryEntry(item: try JSONDecoder().decode(PendingAttendance.self, from: Self.data(row, 0) ?? Data()),
                         status: Self.text(row, 1), reason: Self.text(row, 2))
        }
    }

    public func frame(clientID: String) throws -> Data {
        let frames = try run("SELECT frame FROM queue WHERE client_id=?", [clientID]) { Self.data($0, 0) }
        guard let sealed = frames.first ?? nil else { throw StoreError(message: "no frame") }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key)
    }

    /// Call only with the server's answer for this entry: the frame is deleted, the outcome is kept.
    public func complete(clientID: String, result: BatchResult) throws {
        try run("UPDATE queue SET frame=NULL, status=?, reason=? WHERE client_id=?",
                [result.status, result.reason, clientID])
    }

    /// Sign-out: removes this user's entries only, never another account's unsent ones.
    public func wipe(userCode: String) throws { try run("DELETE FROM queue WHERE user_code=?", [userCode]) }

    private func run(_ sql: String, _ values: [Any?] = []) throws {
        _ = try run(sql, values) { _ in () }
    }

    private func run<T>(_ sql: String, _ values: [Any?] = [], row: (OpaquePointer) throws -> T) throws -> [T] {
        lock.lock()
        defer { lock.unlock() }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case let text as String: sqlite3_bind_text(statement, index, text, -1, transient)
            case let number as Double: sqlite3_bind_double(statement, index, number)
            case let data as Data:
                _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), transient) }
            default: sqlite3_bind_null(statement, index)
            }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(try row(statement))
            case SQLITE_DONE: return rows
            default: throw failure()
            }
        }
    }

    private func failure() -> StoreError { StoreError(message: String(cString: sqlite3_errmsg(db))) }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(row, column).map { String(cString: $0) }
    }

    private static func data(_ row: OpaquePointer, _ column: Int32) -> Data? {
        sqlite3_column_blob(row, column).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(row, column))) }
    }
}
