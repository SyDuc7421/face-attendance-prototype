import Foundation

/// Small secrets (token, template, queue key). `set(nil, key)` deletes.
public protocol SecretStore {
    func get(_ key: String) -> Data?
    func set(_ data: Data?, _ key: String) throws
}

/// For tests.
public final class MemoryStore: SecretStore, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()

    public init() {}

    public func get(_ key: String) -> Data? { lock.withLock { values[key] } }
    public func set(_ data: Data?, _ key: String) { lock.withLock { values[key] = data } }
}
