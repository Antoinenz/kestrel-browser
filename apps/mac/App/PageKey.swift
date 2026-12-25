import Foundation

/// Pages can store encryption keys. WebKit encrypts those with one key of the app, and this gives every profile its own.
///
/// It is a file that only this user can read, like the cookies beside it. The keychain would ask for the user's password
/// after every update, because the app is not signed through Apple's paid program.
actor PageKey {
    private let file: URL?
    private var key: Data?

    /// Without a file the key is forgotten with the window.
    init(file: URL?) { self.file = file }

    /// Nothing if it cannot be kept. The page then cannot store its key, and nothing old is overwritten.
    var value: Data? {
        if key == nil { key = file.map(kept) ?? Self.random() }
        return key
    }

    private func kept(_ file: URL) -> Data? {
        if let old = try? Data(contentsOf: file) { return old.count == 16 ? old : nil }
        guard !FileManager.default.fileExists(atPath: file.path), let new = Self.random() else { return nil }
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return FileManager.default.createFile(atPath: file.path, contents: new, attributes: [.posixPermissions: 0o600]) ? new : nil
    }

    private static func random() -> Data? {
        var bytes = [UInt8](repeating: 0, count: 16)
        return SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess ? Data(bytes) : nil
    }
}
