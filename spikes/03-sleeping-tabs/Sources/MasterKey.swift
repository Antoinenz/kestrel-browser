import Foundation
import Security

/// The app's key for encryption keys that pages store. The real app should use the keychain, and be signed with the
/// same certificate every time.
enum MasterKey {
    /// For windows that keep nothing.
    static let passing = random()
    /// In a file that only this user can read, beside the site data it belongs to.
    static let kept: Data = {
        let folder = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "browser")
        let file = folder.appending(path: "page-keys.key")
        if let key = try? Data(contentsOf: file), key.count == 16 { return key }
        let key = random()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: key, attributes: [.posixPermissions: 0o600])
        return key
    }()

    private static func random() -> Data {
        var key = Data(count: 16)
        let status = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        precondition(status == errSecSuccess)
        return key
    }
}
