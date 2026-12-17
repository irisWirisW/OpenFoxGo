import Foundation
import Security

struct SavedAccount: Codable, Equatable {
    let uid: Int64
    let nickname: String

    var displayName: String {
        nickname.isEmpty ? "UID \(uid)" : "\(nickname)（\(uid)）"
    }
}

@MainActor
protocol SavedAccountTokenStore {
    func token(for uid: Int64) throws -> String?
    func save(_ token: String, for uid: Int64) throws
    func remove(for uid: Int64) throws
    func removeAll() throws
}

struct KeychainAccountTokens: SavedAccountTokenStore {
    private func query(_ uid: Int64? = nil) -> [String: Any] {
        var attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "OpenFoxGo.saved-account-session"
        ]
        if let uid { attributes[kSecAttrAccount as String] = String(uid) }
        return attributes
    }

    func token(for uid: Int64) throws -> String? {
        var attributes = query(uid)
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ token: String, for uid: Int64) throws {
        var attributes = query(uid)
        let value = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(attributes as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            attributes[kSecValueData as String] = Data(token.utf8)
            try check(SecItemAdd(attributes as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    func remove(for uid: Int64) throws {
        try delete(query(uid))
    }

    func removeAll() throws {
        try delete(query())
    }

    private func delete(_ attributes: [String: Any]) throws {
        let status = SecItemDelete(attributes as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
