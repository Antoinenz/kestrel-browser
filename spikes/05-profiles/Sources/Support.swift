import AppKit
import WebKit

struct Stats: CustomStringConvertible {
    let sorted: [Double]
    init(_ values: [Double]) { sorted = values.sorted() }
    var median: Double { sorted.isEmpty ? .nan : sorted[sorted.count / 2] }
    var description: String { String(format: "median %.1f, %.1f to %.1f (n=%d)", median, sorted.first ?? .nan, sorted.last ?? .nan, sorted.count) }
}

/// Progress notes on the error stream, with `NOTES=1`.
func note(_ text: @autoclosure () -> String) {
    if ProcessInfo.processInfo.environment["NOTES"] != nil { FileHandle.standardError.write(Data(String(format: "[%.0f] %@\n", now().truncatingRemainder(dividingBy: 1e6), text()).utf8)) }
}
func now() -> Double { CACurrentMediaTime() * 1000 }
func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

/// The profiles of these checks. Fixed, so that a later run finds the same ones.
enum Profile {
    static let a = UUID(uuidString: "5A000000-0000-4000-8000-00000000000A")!
    static let b = UUID(uuidString: "5A000000-0000-4000-8000-00000000000B")!
    static let c = UUID(uuidString: "5A000000-0000-4000-8000-00000000000C")!

    /// Removes the profiles of an earlier run. WebKit crashes if `remove` is the first thing it is asked to do,
    /// so a store is made first (see `--check-teardown`).
    @MainActor static func reset() async {
        _ = WKWebsiteDataStore.nonPersistent()
        for id in [a, b, c] {
            do { try await WKWebsiteDataStore.remove(forIdentifier: id); note("removed \(id)") } catch { note("\(id): \(error)") }
            try? FileManager.default.removeItem(at: Disk.extensions(id))
        }
    }
}

/// One web view and the few things the checks do with it.
@MainActor final class Page: NSObject, WKNavigationDelegate, WKWebExtensionTab {
    let web: WKWebView
    weak var host: ExtensionHost?
    private(set) var committed: Double?
    private(set) var failure: String?
    private var waiter: CheckedContinuation<Void, Never>?

    /// The window is behind all others and never becomes the key window.
    private static let window: NSWindow = {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.orderBack(nil)
        return w
    }()

    init(_ store: WKWebsiteDataStore, extensions: WKWebExtensionController? = nil, attached: Bool = true) {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        c.webExtensionController = extensions
        c.applicationNameForUserAgent = "Version/27.0 Safari/605.1.15"
        c.preferences.inactiveSchedulingPolicy = .none
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), configuration: c)
        super.init()
        web.navigationDelegate = self
        // Lets pages run while other windows cover this one. Only for checks.
        web.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        if attached { Self.window.contentView!.addSubview(web) }
    }

    /// Runs something that navigates and waits until it has finished, failed, or taken 15 seconds.
    @discardableResult func navigate(_ action: (WKWebView) -> Void) async -> Page {
        committed = nil; failure = nil
        let limit = Task { try await Task.sleep(for: .seconds(15)); failure = "took more than 15 s"; done() }
        await withCheckedContinuation { waiter = $0; action(web) }
        limit.cancel()
        note("\(web.url?.absoluteString ?? "-") \(failure ?? "ok")")
        return self
    }
    @discardableResult func load(_ path: String, _ policy: URLRequest.CachePolicy = .useProtocolCachePolicy) async -> Page {
        await navigate { $0.load(URLRequest(url: URL(string: path, relativeTo: Site.home)!, cachePolicy: policy)) }
    }
    /// Runs a script in the page. Gives up after 10 seconds.
    @discardableResult func js(_ code: String, _ arguments: [String: Any] = [:]) async -> Any? {
        defer { note("script done") }
        do {
            return try await web.callAsyncJavaScript("""
            const work = (async () => { \(code) })();
            return await Promise.race([work, new Promise(r => setTimeout(() => r('timed out'), 10000))]);
            """, arguments: arguments, contentWorld: .page)
        } catch { return "script failed: \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error.localizedDescription)" }
    }
    func close() { web.stopLoading(); web.navigationDelegate = nil; web.removeFromSuperview() }

    /// Not public. Without it WebKit reads the key from the login keychain, and macOS asks for the keychain password
    /// after every rebuild, because an ad-hoc signature is a new one each time. The page hangs until that is answered.
    @objc(_webCryptoMasterKeyForWebView:completionHandler:)
    func masterKey(for view: WKWebView, done: @escaping (Data?) -> Void) { done(Keys.master(view.configuration.websiteDataStore)) }

    private func done() { waiter?.resume(); waiter = nil }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { committed = now() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { failure = error.localizedDescription; done() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { failure = error.localizedDescription; done() }

    func webView(for context: WKWebExtensionContext) -> WKWebView? { web }
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { host }
}

/// WebKit's helper processes that belong to this app. Only right in a step, see `Relaunch`.
enum Processes {
    struct One { let kind: String, pid: pid_t, mb: Double }

    static func footprint(_ pid: pid_t) -> Double { usage(pid).map { Double($0.ri_phys_footprint) / 1_048_576 } ?? .nan }
    static func peak(_ pid: pid_t) -> Double { usage(pid).map { Double($0.ri_lifetime_max_phys_footprint) / 1_048_576 } ?? .nan }
    private static func usage(_ pid: pid_t) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? info : nil
    }

    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private static let responsible = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid").map { unsafeBitCast($0, to: Responsible.self) }

    static func ours() -> [One] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let me = getpid()
        return pids.prefix(n).compactMap { pid in
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            let name = (String(cString: path) as NSString).lastPathComponent
            guard name.hasPrefix("com.apple.WebKit."), responsible?(pid) == me else { return nil }
            return One(kind: String(name.dropFirst("com.apple.WebKit.".count)), pid: pid, mb: footprint(pid))
        }.sorted { ($0.kind, $0.pid) < ($1.kind, $1.pid) }
    }
    static func sum() -> Double { ours().map(\.mb).reduce(footprint(getpid()), +) }
    static func line() -> String {
        ours().map { String(format: "%@ %.0f", $0.kind, $0.mb) }.joined(separator: ", ") + String(format: "; app %.0f; together %.0f MB", footprint(getpid()), sum())
    }
}

/// Files that belong to this app, also those its WebKit processes keep in the temporary folders.
enum Disk {
    static let id = "com.antoinenz.kestrel.spike5"
    static let library = URL.libraryDirectory

    /// Where the extensions of a profile keep their data.
    static func extensions(_ profile: UUID) -> URL { library.appending(path: "WebKit/\(id)/WebExtensions/\(profile.uuidString)") }

    static func roots() -> [URL] {
        var parents = ["WebKit", "Caches", "HTTPStorages", "Cookies", "Application Support", "Preferences", "Saved Application State"].map { library.appending(path: $0) }
        for name in [_CS_DARWIN_USER_CACHE_DIR, _CS_DARWIN_USER_TEMP_DIR] {
            var buffer = [CChar](repeating: 0, count: 1024)
            if confstr(name, &buffer, buffer.count) > 0 { parents.append(URL(filePath: String(cString: buffer))) }
        }
        return parents.flatMap { parent in
            ((try? FileManager.default.contentsOfDirectory(atPath: parent.path())) ?? []).filter { $0.contains(id) }.map { parent.appending(path: $0) }
        }
    }
    static func files(_ url: URL) -> [(path: String, size: Int)] {
        let size = { (u: URL) in (try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0 }
        guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey]) else { return [] }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder) else { return [] }
        if !isFolder.boolValue { return [(url.path(percentEncoded: false), size(url))] }
        // The cache keeps large answers under two names. The space is only used once.
        var known = Set<UInt64>()
        return walk.compactMap { ($0 as? URL) }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }.map {
            let path = $0.path(percentEncoded: false)
            var info = stat()
            let isNew = lstat(path, &info) != 0 || known.insert(info.st_ino).inserted
            return (path, isNew ? size($0) : 0)
        }
    }
    static func all() -> [(path: String, size: Int)] { roots().flatMap(files) }
    static func short(_ path: String) -> String { path.replacingOccurrences(of: library.path(percentEncoded: false), with: "") }
    /// Files that hold the given word, in the encodings WebKit uses.
    static func containing(_ word: String, in files: [(path: String, size: Int)]? = nil) -> [String] {
        let patterns = [Data(word.utf8), word.data(using: .utf16LittleEndian)!]
        return (files ?? all()).filter { f in
            guard let data = try? Data(contentsOf: URL(filePath: f.path), options: .mappedIfSafe) else { return false }
            return patterns.contains { data.range(of: $0) != nil }
        }.map { short($0.path) }
    }
}

/// Starts this app again for one step, so that nothing is left in memory from the step before.
enum Relaunch {
    private typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

    static func step(_ arguments: String..., quiet: Bool = false) async -> String {
        let output = await Task.detached { spawn(["--step"] + arguments) }.value
        if !quiet { print(output, terminator: "") }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The new app answers for its own WebKit processes. Otherwise macOS counts them as belonging to the terminal
    /// or whatever else started it, together with those of other apps.
    private static func spawn(_ arguments: [String]) -> String {
        let path = Bundle.main.executablePath!
        var attributes: posix_spawnattr_t?, actions: posix_spawn_file_actions_t?, pid = pid_t(0)
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawnattr_destroy(&attributes); posix_spawn_file_actions_destroy(&actions) }
        if let disclaim = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") {
            _ = unsafeBitCast(disclaim, to: Disclaim.self)(&attributes, 1)
        }
        let pipe = Pipe()
        posix_spawn_file_actions_adddup2(&actions, pipe.fileHandleForWriting.fileDescriptor, 1)
        posix_spawn_file_actions_addclose(&actions, pipe.fileHandleForReading.fileDescriptor)
        var argv = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        guard posix_spawn(&pid, path, &actions, &attributes, &argv, environ) == 0 else { return "could not start" }
        try? pipe.fileHandleForWriting.close()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        return status & 0x7f == 0 ? output : output + "  crashed or killed, signal \(status & 0x7f)\n"
    }
}
