import Foundation
import Security

/// Stores access tokens. Tests get a version that keeps them in memory.
struct NtfyTokenStore: Sendable {
    var read: @Sendable (_ id: String) -> String?
    var save: @Sendable (_ id: String, _ token: String) throws -> Void
    var delete: @Sendable (_ id: String) -> Void

    struct SaveError: Error, LocalizedError {
        let code: OSStatus
        var errorDescription: String? { L("The access token could not be saved to Keychain (\(code)).", "Erişim anahtarı Anahtar Zinciri'ne kaydedilemedi (\(code)).") }
    }

    static let keychain: NtfyTokenStore = {
        @Sendable func query(_ id: String) -> [CFString: Any] {
            [kSecClass: kSecClassGenericPassword, kSecAttrService: "Bud ntfy", kSecAttrAccount: id]
        }
        return NtfyTokenStore(
            read: { id in
                var q = query(id)
                q[kSecReturnData] = true
                var out: CFTypeRef?
                guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
                return String(data: d, encoding: .utf8)
            },
            save: { id, token in
                var q = query(id)
                q[kSecValueData] = Data(token.utf8)
                let code = SecItemAdd(q as CFDictionary, nil)
                guard code == errSecSuccess else { throw SaveError(code: code) }
            },
            delete: { id in SecItemDelete(query(id) as CFDictionary) }
        )
    }()
}
