import Foundation
import Security

/// The API key of the user, kept in the login keychain and never in the preferences or the library.
struct ClaudeKeyStore: Sendable {
    static let standard = ClaudeKeyStore(service: "la.felixaya.folio.claude")
    private static let account = "api-key"

    let service: String

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: Self.account]
    }

    /// Whether there is a key. Does not read it, so the system never has to ask for permission.
    var hasKey: Bool {
        SecItemCopyMatching(query.merging([kSecReturnAttributes: true]) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    func read() throws -> String? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Self.error(status) }
        return String(data: data, encoding: .utf8)
    }

    func save(_ key: String) throws {
        let value = [kSecValueData: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            let label: [CFString: Any] = [kSecAttrLabel: "Folio: Claude API key"]
            status = SecItemAdd(query.merging(value) { $1 }.merging(label) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Self.error(status) }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    private static func error(_ status: OSStatus) -> ClaudeError {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)"
        return ClaudeError(kind: .invalidKey, message: "The key could not be read from the keychain. \(reason)")
    }
}
