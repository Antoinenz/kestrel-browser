import AppKit
import CryptoKit

/// Keeps the app up to date by itself. A new version is downloaded and checked in the background, and put in place when
/// the app quits. Only what was signed with the key behind `UpdateKey` is ever used (docs/14-releases.md).
final class Updater {
    /// What `update.json` says about the newest version.
    nonisolated struct Release: Codable {
        let version: String
        let url: URL
        let sha256: String
        let minimumSystem: String
        let notes: String
    }
    enum Problem: LocalizedError {
        case signature, damaged, needsSystem(String), cannotReplace(String)
        var errorDescription: String? {
            switch self {
            case .signature: String(localized: "The update is not signed by the maker of this app, so it was not used.")
            case .damaged: String(localized: "The update arrived damaged. Please try again later.")
            case .needsSystem(let version): String(localized: "The newest version needs macOS \(version) or later.")
            case .cannotReplace(let reason): String(localized: "The new version could not be put in place: \(reason)")
            }
        }
    }

    private let feed: URL
    private let key: Curve25519.Signing.PublicKey
    /// The app to replace: this one, except in checks.
    private let app: URL
    /// Downloaded, checked, and waiting to be put in place.
    private(set) var ready: (release: Release, app: URL)?
    /// One per window, by window id.
    var onChange: [Int64: () -> Void] = [:]
    private var timer: Timer?
    private var looking: Task<Void, any Error>?

    /// Nothing for apps without a feed, such as those built for trying things out.
    convenience init?() {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let feed = (info["UpdateFeed"] as? String).flatMap(URL.init(string:)), feed.scheme == "https",
              let key = (info["UpdateKey"] as? String).flatMap(Data.init(hex:)) else { return nil }
        self.init(feed: feed, key: key, app: Bundle.main.bundleURL)
    }
    init?(feed: URL, key: Data, app: URL) {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else { return nil }
        (self.feed, self.key, self.app) = (feed, key, app)
    }

    // MARK: When to look

    /// Looks shortly after the start and then every six hours, if the user lets it.
    func start() {
        Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.removeLeftovers()
                self?.lookQuietly()
            }
        }
        timer = .scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.lookQuietly() } }
        timer?.tolerance = 1800
    }
    /// Without internet, or in the middle of a release, the next time will do.
    private func lookQuietly() {
        if Settings.updatesAutomatically { Task { try? await look() } }
    }

    /// Gets a newer version ready if there is one. Who asks while it is already being fetched waits for that one.
    func look() async throws {
        let task = looking ?? Task {
            defer { looking = nil }
            try await fetchNewer()
        }
        looking = task
        try await task.value
    }
    private func fetchNewer() async throws {
        let manifest = try await fetch("update.json"), signature = try await fetch("update.json.sig")
        guard key.isValidSignature(signature, for: manifest) else { throw Problem.signature }
        let release = try JSONDecoder().decode(Release.self, from: manifest)
        guard Self.isNewer(release.version, than: ready?.release.version ?? version) else { return }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        guard !Self.isNewer(release.minimumSystem, than: "\(system.majorVersion).\(system.minorVersion)") else { throw Problem.needsSystem(release.minimumSystem) }

        let (zip, _) = try await OpenProfile.web.download(from: release.url)
        defer { try? FileManager.default.removeItem(at: zip) }
        let new = try await Self.unpack(zip, release, for: app)
        if let old = ready { try? FileManager.default.removeItem(at: old.app.deletingLastPathComponent()) }
        ready = (release, new)
        onChange.values.forEach { $0() }
    }

    private var version: String { Self.info(app)["CFBundleShortVersionString"] as? String ?? "0" }

    private func fetch(_ name: String) async throws -> Data {
        let request = URLRequest(url: feed.appending(path: name), cachePolicy: .reloadIgnoringLocalCacheData)
        let (data, reply) = try await OpenProfile.web.data(for: request)
        guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    // MARK: Checking

    /// Unpacks next to nothing the user sees, but on the app's drive, so that putting it in place is one step.
    @concurrent nonisolated private static func unpack(_ zip: URL, _ release: Release, for app: URL) async throws -> URL {
        let sum = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard sum == release.sha256.lowercased() else { throw Problem.damaged }
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            try run("/usr/bin/ditto", "-x", "-k", zip.path, folder.path)
            guard let new = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" })
            else { throw Problem.damaged }
            // It must be this app, and really the version that was promised, not an old one with known holes.
            let (old, info) = (info(app), info(new))
            guard info["CFBundleIdentifier"] as? String == old["CFBundleIdentifier"] as? String,
                  info["CFBundleShortVersionString"] as? String == release.version, isIntact(new) else { throw Problem.damaged }
            // macOS marks it as from the web and would refuse to open it. Its signature was checked instead.
            try run("/usr/bin/xattr", "-dr", "com.apple.quarantine", new.path)
            return new
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// From the file, because `Bundle` remembers what was there before.
    nonisolated static func info(_ app: URL) -> [String: Any] {
        (try? Data(contentsOf: app.appending(path: "Contents/Info.plist"))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
    }

    nonisolated static func isIntact(_ app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), nil) == errSecSuccess
    }

    @discardableResult nonisolated private static func run(_ tool: String, _ arguments: String...) throws -> String {
        let process = Process(), errors = Pipe()
        (process.executableURL, process.arguments, process.standardError) = (URL(filePath: tool), arguments, errors)
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Problem.cannotReplace(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return text
    }

    // MARK: Putting it in place

    /// Swaps the waiting version with the app. Only asks for an administrator's password when the user is waiting for it.
    func install(mayAsk: Bool = false) throws {
        guard let (_, new) = ready else { return }
        Self.share(new, in: app.deletingLastPathComponent())
        // Both apps change places at once, so there is no moment without one.
        if !Self.swap(new, app) {
            let reason = String(cString: strerror(errno))
            if try !swapWithinFolder(new) {
                guard mayAsk else { throw Problem.cannotReplace(reason) }
                try Self.replaceAsAdministrator(app, with: new)
            }
        }
        ready = nil
        try? FileManager.default.removeItem(at: new.deletingLastPathComponent())
    }
    nonisolated private static func swap(_ a: URL, _ b: URL) -> Bool { renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 }

    /// An app that belongs to another account of this Mac can't leave its folder, but whoever may write to the folder can
    /// give it another name there. False if not even that is allowed; then everything is as it was.
    private func swapWithinFolder(_ new: URL) throws -> Bool {
        let near = leftover(UUID().uuidString)
        guard rename(new.path, near.path) == 0 else { return false }
        guard Self.swap(near, app) else {
            guard rename(near.path, new.path) == 0 else { throw Problem.cannotReplace(String(cString: strerror(errno))) }
            return false
        }
        // This is the old one now. Unless it is shared, only the account it belongs to can delete it: `removeLeftovers`.
        try? FileManager.default.removeItem(at: near)
        return true
    }
    /// Next to the app, hidden, and without the ending of an app, so that macOS doesn't offer to open it.
    private func leftover(_ id: String) -> URL { app.deletingLastPathComponent().appending(path: ".\(app.lastPathComponent).\(id).old") }
    /// Old versions that the account which replaced them could not delete, but this one can.
    func removeLeftovers() {
        let folder = app.deletingLastPathComponent(), (start, end) = (".\(app.lastPathComponent).", ".old")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(start) && name.hasSuffix(end) {
            if UUID(uuidString: String(name.dropFirst(start.count).dropLast(end.count))) != nil { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        }
    }

    /// Whoever may replace the app because the folder is theirs to write to, as that of every administrator is, may also
    /// delete it. So the next update doesn't depend on which account made this one.
    nonisolated private static func share(_ new: URL, in folder: URL) {
        var about = stat()
        guard stat(folder.path, &about) == 0, about.st_mode & S_IWGRP != 0, about.st_mode & S_ISVTX == 0 else { return }
        for file in [new.path] + (FileManager.default.subpaths(atPath: new.path) ?? []).map({ new.path + "/" + $0 }) {
            var its = stat()
            guard lstat(file, &its) == 0, its.st_mode & S_IFMT != S_IFLNK, chown(file, uid_t.max, about.st_gid) == 0 else { continue }
            chmod(file, (its.st_mode & 0o7777) | S_IWGRP)
        }
    }

    private static func replaceAsAdministrator(_ app: URL, with new: URL) throws {
        // macOS keeps even administrators out of the folder for temporary files of an account, but not out of this one.
        var place = Array("/private/tmp/update.XXXXXX".utf8CString)
        guard mkdtemp(&place) != nil else { throw Problem.cannotReplace(String(cString: strerror(errno))) }
        let folder = URL(filePath: String(decoding: place.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self))
        defer { try? FileManager.default.removeItem(at: folder) }
        let open = folder.appending(path: new.lastPathComponent)
        try FileManager.default.moveItem(at: new, to: open)
        do {
            let text = { (s: String) in "\"" + s.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\"" }
            let prompt = String(localized: "The new version is about to be put in place.")
            try run("/usr/bin/osascript", "-e", "do shell script \(text(script(app, open))) with prompt \(text(prompt)) with administrator privileges")
        } catch {
            // Still there for another try.
            try? FileManager.default.moveItem(at: open, to: new)
            throw error
        }
    }
    /// What an administrator runs. The app then belongs to the system and its administrators, so that no other account can
    /// change what everyone opens.
    nonisolated static func script(_ app: URL, _ new: URL) -> String {
        let quote = { (url: URL) in "'" + url.path.replacing("'", with: "'\\''") + "'" }
        let (app, new, old) = (quote(app), quote(new), quote(app.appendingPathExtension("old")))
        return "rm -rf \(old) && mv \(app) \(old) && { mv \(new) \(app) || { mv \(old) \(app); exit 1; }; } && rm -rf \(old) && { chown -R root:admin \(app) && chmod -R g+w \(app) || true; }"
    }

    /// Opens the app again once this one has quit. Right after that macOS sometimes only brings the old one forward,
    /// so this looks whether the new one runs, and tries again if not.
    func openAfterQuitting() throws {
        let script = """
        while kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$1"
        for i in 1 2 3; do open "$1"; sleep 3; pgrep -f "$1/Contents/MacOS/" && exit; done
        """
        let process = Process()
        (process.executableURL, process.arguments) = (URL(filePath: "/bin/sh"), ["-c", script, "sh", app.path])
        (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try process.run()
    }
}

extension Data {
    init?(hex: String) {
        guard hex.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = [], rest = hex[...]
        while !rest.isEmpty {
            guard let byte = UInt8(rest.prefix(2), radix: 16) else { return nil }
            bytes.append(byte)
            rest = rest.dropFirst(2)
        }
        self.init(bytes)
    }
}
