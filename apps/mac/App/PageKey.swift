import Foundation
import Security

/// Pages can store encryption keys. WebKit encrypts those with one key of the app, and this gives every profile
/// its own. It lives in the keychain, which only asks the user again if the app is signed differently.
actor PageKey {
    private let account: String?
    private var key: Data?

    /// Without a profile the key is forgotten with the window.
    init(profile: String?) { account = profile }

    /// Nothing when the keychain refuses. The page then cannot store its key, and nothing old is overwritten.
    var value: Data? {
        if key == nil { key = account.map(kept) ?? Self.random() }
        return key
    }

    private func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrAccount: account, kSecAttrService: (Bundle.main.bundleIdentifier ?? "browser") + ".page-keys"]
    }

    /// For a profile that is deleted.
    func forget() {
        key = nil
        if let account { SecItemDelete(query(account) as CFDictionary) }
    }

    private func kept(_ account: String) -> Data? {
        let query = query(account)
        var found: CFTypeRef?
        switch SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found) {
        case errSecSuccess: return found as? Data
        case errSecItemNotFound:
            guard let new = Self.random(), SecItemAdd(query.merging([kSecValueData: new]) { $1 } as CFDictionary, nil) == errSecSuccess else { return nil }
            return new
        default: return nil
        }
    }

    private static func random() -> Data? {
        var bytes = [UInt8](repeating: 0, count: 16)
        return SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess ? Data(bytes) : nil
    }
}
