import Foundation
import Security

/// API keys for model servers, one per server host. Never written to a file or a log.
@MainActor
protocol ModelServerKeyStoring: AnyObject {
    func key(for host: String) -> String?
    /// Nil or empty removes the key.
    func setKey(_ key: String?, for host: String)
}

/// The keys in the login Keychain, as generic passwords under their own service.
@MainActor
final class KeychainModelServerKeys: ModelServerKeyStoring {
    static let service = "io.github.emadabdelhamied.lintel.model-servers"

    private func query(_ host: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: host.lowercased()]
    }

    func key(for host: String) -> String? {
        var q = query(host)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setKey(_ key: String?, for host: String) {
        SecItemDelete(query(host) as CFDictionary)
        guard let key, !key.isEmpty else { return }
        var q = query(host)
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        q[kSecAttrLabel as String] = "\(Brand.name): model server API key (\(host))"
        SecItemAdd(q as CFDictionary, nil)
    }
}

/// Keys kept in memory: scratch profiles (PLINTH_STORAGE) and tests never touch the Keychain.
@MainActor
final class InMemoryModelServerKeys: ModelServerKeyStoring {
    private var keys: [String: String] = [:]

    func key(for host: String) -> String? { keys[host.lowercased()] }

    func setKey(_ key: String?, for host: String) {
        keys[host.lowercased()] = (key?.isEmpty ?? true) ? nil : key
    }
}
