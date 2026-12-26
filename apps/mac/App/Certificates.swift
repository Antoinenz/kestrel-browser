import CryptoKit
import Foundation
import Security

/// Servers that the user went on to although macOS does not trust their certificate, such as a router at home. Good for that
/// one certificate at that one address, so somebody else with one of their own is noticed.
final class Certificates {
    private let file: URL?
    /// The certificate's SHA-256 for each host and port.
    private var known: [String: String]

    /// No longer trusted since the app was started. WebKit would go on without asking, as long as it remembers the connection.
    private(set) var refused: [String: SecTrust] = [:]

    /// Without a file they are forgotten with the window.
    init(file: URL?) {
        self.file = file
        known = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    func accepts(_ trust: SecTrust, at place: String) -> Bool { known[place] != nil && known[place] == Self.mark(trust) }
    /// Another one than the user went on to.
    func isNew(_ trust: SecTrust, at place: String) -> Bool { known[place] != nil && known[place] != Self.mark(trust) }
    func accept(_ trust: SecTrust, at place: String) {
        (known[place], refused[place]) = (Self.mark(trust), nil)
        save()
    }
    func refuse(_ trust: SecTrust, at place: String) {
        (known[place], refused[place]) = (nil, trust)
        save()
    }

    /// Asks macOS, but not the internet, so it is quick.
    static func isStrange(_ trust: SecTrust) -> Bool {
        SecTrustSetNetworkFetchAllowed(trust, false)
        return !SecTrustEvaluateWithError(trust, nil)
    }

    static func place(_ url: URL) -> String { "\(url.host()?.lowercased() ?? ""):\(url.port ?? 443)" }
    static func place(_ space: URLProtectionSpace) -> String { "\(space.host.lowercased()):\(space.port)" }
    private static func mark(_ trust: SecTrust) -> String? {
        guard let first = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return nil }
        return SHA256.hash(data: SecCertificateCopyData(first) as Data).map { String(format: "%02x", $0) }.joined()
    }
    private func save() {
        guard let file, let data = try? JSONEncoder().encode(known) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
