import Foundation
import Security

public struct KeychainStore: SecretStore {
    private let service: String

    public init(service: String = "FaceAttendance") { self.service = service }

    private func query(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key]
    }

    public func get(_ key: String) -> Data? {
        var result: CFTypeRef?
        let search = query(key).merging([kSecReturnData: true]) { $1 }
        return SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    public func set(_ data: Data?, _ key: String) throws {
        SecItemDelete(query(key) as CFDictionary)
        guard let data else { return }
        let item = query(key).merging([kSecValueData: data,
                                       kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
