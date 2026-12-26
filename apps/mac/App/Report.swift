import AppKit
import BrowserCore
import Observation
import OSLog
import UniformTypeIdentifiers

/// A report about a problem while it is being written. What the window shows of it is exactly what is sent.
@Observable final class Report {
    struct Shot: Identifiable {
        let id = UUID()
        let image: NSImage, data: Data
    }
    enum Failure: Error { case tooMany, full, unreachable }

    var what = ""
    var email = ""
    private(set) var shots: [Shot] = []
    var hasDetails = true
    var hasTrail = true
    var hasCrash = true
    var hasExtensions = false
    var hasLog = false { didSet { if hasLog { readLog() } } }

    @ObservationIgnored let session: Session
    private var trail: [String] = []
    private var details: [String] = []
    private var extensions: [String] = []
    private(set) var crash: Crash?
    private(set) var log: [String]?

    init(session: Session) {
        self.session = session
        look()
    }
    /// When the window opens, also over one that was begun before.
    func look() {
        (trail, details, crash) = (Trail.lines(), Self.details(session), Crash.last())
        extensions = session.currentProfile.extensions?.known.filter(\.isOn).map(\.name) ?? []
        log = nil
        if hasLog { readLog() }
    }
    var hasAnyExtensions: Bool { !extensions.isEmpty }
    /// The log takes a few seconds.
    var isReading: Bool { hasLog && log == nil }
    var isEmpty: Bool { what.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && shots.isEmpty }

    /// All of it, except the pictures.
    var text: String {
        var parts = [what.trimmingCharacters(in: .whitespacesAndNewlines)]
        let email = email.trimmingCharacters(in: .whitespaces)
        if !email.isEmpty { parts.append("Answer to: \(email)") }
        func add(_ wanted: Bool, _ title: String, _ lines: [String]) { if wanted, !lines.isEmpty { parts.append(([title + ":"] + lines).joined(separator: "\n")) } }
        add(hasDetails, "App and Mac", details)
        add(hasExtensions, "Extensions", extensions)
        add(hasTrail, "Done lately", trail)
        add(hasCrash, "Last crash", crash?.lines ?? [])
        add(hasLog, "Errors in the log", log ?? ["…"])
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func details(_ session: Session) -> [String] {
        func system(_ name: String) -> String {
            var size = 0
            sysctlbyname(name, nil, &size, nil, 0)
            var text = [UInt8](repeating: 0, count: size)
            sysctlbyname(name, &text, &size, nil, 0)
            return String(decoding: text.prefix { $0 != 0 }, as: UTF8.self)
        }
        let info = ProcessInfo.processInfo, tabs = session.windows.flatMap(\.tabs), app = NSApp.effectiveAppearance
        let look = [app.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? "dark" : "light", Settings.hasTabsAtSide ? "tabs at the side" : "tabs on top",
                    NSScroller.preferredScrollerStyle == .overlay ? "scroll bars that hide" : "scroll bars that stay"]
        return ["\(name) \(AppDelegate.version)", "macOS \(info.operatingSystemVersionString)",
                "\(system("hw.model")), \(info.physicalMemory >> 30) GB, \(NSScreen.screens.count) screen(s)",
                "\(session.windows.count) windows, \(tabs.count) tabs, \(tabs.filter(\.isAsleep).count) asleep", look.joined(separator: ", ")]
    }
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""

    // MARK: Pictures

    static let mostShots = 4

    func add(_ image: CGImage) async {
        let room = Int(reportRoom()) / Self.mostShots
        guard shots.count < Self.mostShots, let data = await Task.detached(operation: { Self.shrink(image, to: room) }).value,
              shots.count < Self.mostShots, let small = NSImage(data: data) else { return }
        shots.append(Shot(image: small, data: data))
    }
    func remove(_ shot: Shot) { shots.removeAll { $0.id == shot.id } }

    /// Draws it anew, so that nothing comes along that a camera or an app has written into the file.
    nonisolated static func shrink(_ image: CGImage, to room: Int) -> Data? {
        var scale = min(1, 2560 / Double(max(image.width, image.height)))
        while true {
            let size = CGSize(width: max(1, (Double(image.width) * scale).rounded()), height: max(1, (Double(image.height) * scale).rounded()))
            guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            c.setFillColor(.white)
            c.fill(CGRect(origin: .zero, size: size))
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(origin: .zero, size: size))
            guard let data = c.makeImage().flatMap({ Picture.pack($0, as: .jpeg, quality: 0.8) }) else { return nil }
            if data.count <= room { return data }
            scale *= 0.75
        }
    }

    // MARK: The log

    private func readLog() {
        guard log == nil else { return }
        Task {
            let lines = await Task.detached(priority: .userInitiated) { Self.errors() }.value
            log = lines.isEmpty ? ["none"] : lines
        }
    }
    /// What this app, with the parts of macOS in it, has written into the log as an error in the last quarter of an hour.
    nonisolated private static func errors() -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return [] }
        let from = store.position(date: .now.addingTimeInterval(-900))
        guard let all = try? store.getEntries(at: from, matching: NSPredicate(format: "messageType == 'error' OR messageType == 'fault'")) else { return [] }
        var lines: [String] = []
        // They complain each time a page's process starts, and nothing is wrong.
        let loud = Set(["defaults", "CFPasteboard", "launchservices", "TCC", "coreaudio", "BaseBoard", "CFBundle"].map { "com.apple.\($0)" })
        for case let one as OSLogEntryLog in all where !loud.contains(one.subsystem) {
            let line = [one.subsystem, one.category, clean(one.composedMessage)].filter { !$0.isEmpty }.joined(separator: ": ")
            if lines.last != line { lines.append(line) }
            if lines.count > 200 { lines.removeFirst(100) }
        }
        return lines.suffix(60)
    }
    /// Without addresses, and without the name of whoever uses this Mac.
    nonisolated static func clean(_ text: String) -> String {
        var text = String(text.prefix(300)).replacing("\n", with: " ")
        if let finder = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            text = finder.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "(address)")
        }
        for name in [NSHomeDirectory(), NSUserName(), NSFullUserName()] where name.count > 2 { text = text.replacing(name, with: "(me)") }
        return text
    }

    // MARK: Sending

    /// Sealed here for the maker of the app. Whoever runs the server can't read it, and is not told who it is from.
    func send() async throws(Failure) {
        let key = Bundle.main.url(forResource: "ReportKey", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let server = Bundle.main.object(forInfoDictionaryKey: "Server") as? String ?? ""
        try await send(to: URL(string: server), key: key)
    }
    func send(to server: URL?, key: String) async throws(Failure) {
        let (text, pictures) = (text, shots.map(\.data))
        guard let server, let body = await Task.detached(operation: { try? sealReport(key: key, text: text, pictures: pictures) }).value else { throw .unreachable }
        var request = URLRequest(url: server.appending(path: "v1/feedback"), timeoutInterval: 60)
        request.httpMethod = "POST"
        request.httpBody = body
        // macOS would tell the versions of everything and the languages of the user.
        for (name, value) in ["Content-Type": "application/json", "User-Agent": "report", "Accept-Language": "en"] { request.setValue(value, forHTTPHeaderField: name) }
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        let connection = URLSession(configuration: settings)
        defer { connection.finishTasksAndInvalidate() }
        switch (try? await connection.data(for: request)).flatMap({ $0.1 as? HTTPURLResponse })?.statusCode {
        case 200: break
        case 429: throw .tooMany
        case 413: throw .full
        default: throw .unreachable
        }
    }
}

/// The last time the app crashed, from what macOS has written about it.
struct Crash {
    let time: Date
    let lines: [String]

    static func last(in folder: URL = .libraryDirectory.appending(path: "Logs/DiagnosticReports"), named app: String = Report.name) -> Crash? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        func time(_ file: URL) -> Date { (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        // "App-2026-…", so that "App" does not find those of "App Dev".
        let ours = files.filter { $0.pathExtension == "ips" && $0.lastPathComponent.hasPrefix(app + "-") && -time($0).timeIntervalSinceNow < 14 * 86_400 }
        guard let last = ours.max(by: { time($0) < time($1) }), let data = try? Data(contentsOf: last), let lines = read(data) else { return nil }
        return Crash(time: time(last), lines: lines)
    }

    /// What broke and where. The file also has numbers that stay the same for a Mac or a start of it, which are left out.
    static func read(_ data: Data) -> [String]? {
        // Two objects: a short one on the first line, and then the long one.
        guard let end = data.firstIndex(of: 10), let head = try? JSONSerialization.jsonObject(with: data[..<end]) as? [String: Any],
              let body = try? JSONSerialization.jsonObject(with: data[end...]) as? [String: Any], let why = body["exception"] as? [String: Any] else { return nil }
        let images = body["usedImages"] as? [[String: Any]] ?? []
        func frames(_ list: Any?) -> [String] {
            (list as? [[String: Any]] ?? []).prefix(40).map { one in
                let image = (one["imageIndex"] as? Int).flatMap { images.indices.contains($0) ? images[$0]["name"] as? String : nil } ?? "?"
                let place = (one["symbol"] as? String).map { "\($0) + \(one["symbolLocation"] as? Int ?? 0)" } ?? "+ \(one["imageOffset"] as? Int ?? 0)"
                return "  \(image)  \(place)"
            }
        }
        var lines = ["version \(head["app_version"] ?? "?") (\(head["build_version"] ?? "?")), \(head["os_version"] ?? "?")",
                     [why["type"], why["signal"], why["subtype"], (body["termination"] as? [String: Any])?["indicator"]].compactMap { $0 as? String }.joined(separator: ", ")]
        for case let said as [String] in (body["asi"] as? [String: Any] ?? [:]).values { lines += said.map(Report.clean) }
        let thrown = frames(body["lastExceptionBacktrace"])
        if !thrown.isEmpty { lines += ["thrown at"] + thrown }
        let threads = body["threads"] as? [[String: Any]] ?? []
        if let n = body["faultingThread"] as? Int, threads.indices.contains(n) { lines += ["thread \(n)"] + frames(threads[n]["frames"]) }
        return lines
    }
}
