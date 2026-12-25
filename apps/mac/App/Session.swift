import AppKit
import BrowserCore

/// Everything that is open: the windows, the profiles in use, and the database behind them.
final class Session {
    let storage: Storage
    let downloads = Downloads()
    let updater: Updater?
    private let folder: URL
    private(set) var windows: [BrowserWindow] = []
    private var profiles: [Int64: OpenProfile] = [:]
    /// Shared by all private windows and gone with the last one.
    private weak var privateProfile: OpenProfile?
    private var nextTab: UInt64
    private var nextWindow: Int64 = 1
    private let main: Profile

    init(folder: URL, updater: Updater? = nil) throws {
        (self.folder, self.updater) = (folder, updater)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        storage = try Storage.open(path: folder.appending(path: "browser.db").path)
        nextTab = try storage.nextTab()
        main = try storage.profiles().first ?? storage.addProfile(name: String(localized: "Personal"), data: Self.isCheck ? ProcessInfo.processInfo.environment["CHECK_PROFILE"] ?? "" : UUID().uuidString)
    }
    /// Checks leave nothing in WebKit's folders.
    static let isCheck = CommandLine.arguments.contains { $0.hasPrefix("--check") }

    func newTabID() -> UInt64 {
        defer { nextTab += 1 }
        return nextTab
    }

    var spares: [OpenProfile] { Array(profiles.values) + [privateProfile].compactMap(\.self) }

    private func profile(_ info: Profile) -> OpenProfile {
        if let open = profiles[info.id] { return open }
        let new = OpenProfile(info, storage: storage, folder: folder)
        new.extensions?.windows = { [weak self] in
            guard let self else { return [] }
            let mine = windows.filter { $0.profile.id == info.id }, order = NSApp.orderedWindows
            return mine.sorted { (order.firstIndex(of: $0.window) ?? .max) < (order.firstIndex(of: $1.window) ?? .max) }
        }
        new.extensions?.openWindow = { [weak self] in self?.newWindow() }
        profiles[info.id] = new
        return new
    }

    /// What would be lost if the app quit now, or nothing.
    var unfinished: String? {
        if downloads.isRunning { return String(localized: "Downloads that are still running will be stopped.") }
        return windows.contains { $0.profile.id == nil } ? String(localized: "Private windows will be closed.") : nil
    }

    func followSettings() { windows.forEach { $0.followSettings() } }
    func bookmarksChanged() { windows.forEach { $0.bookmarksChanged() } }
    /// The one whose history and bookmarks are shown when no window is open, or only a private one.
    var mainProfile: OpenProfile { profile(main) }

    // MARK: Windows

    /// For starting without the windows from the last time.
    func forgetWindows() { for saved in (try? storage.windows()) ?? [] { storage.forgetWindow(id: saved.id) } }

    /// The windows from the last time. False if there were none.
    func restore() -> Bool {
        let known = Dictionary(uniqueKeysWithValues: ((try? storage.profiles()) ?? []).map { ($0.id, $0) })
        for saved in (try? storage.windows()) ?? [] where !saved.tabs.isEmpty {
            nextWindow = max(nextWindow, saved.id + 1)
            add(BrowserWindow(id: saved.id, session: self, profile: profile(known[saved.profile] ?? main), saved: saved))
        }
        return !windows.isEmpty
    }

    @discardableResult func newWindow(isPrivate: Bool = false) -> BrowserWindow {
        let profile: OpenProfile
        if isPrivate {
            profile = privateProfile ?? OpenProfile(marks: self.profile(main).core)
            privateProfile = profile
        } else { profile = self.profile(main) }
        defer { nextWindow += 1 }
        return add(BrowserWindow(id: nextWindow, session: self, profile: profile))
    }

    @discardableResult private func add(_ new: BrowserWindow) -> BrowserWindow {
        // Where the last one was, or a step below another one that is open.
        if !new.window.setFrameUsingName("Browser") { new.window.center() }
        if let front = front?.window { new.window.cascadeTopLeft(from: front.cascadeTopLeft(from: .zero)) }
        windows.append(new)
        if Self.isCheck { new.window.orderBack(nil) } else { new.window.makeKeyAndOrderFront(nil) }
        return new
    }

    /// The window that is used now, or was last.
    var front: BrowserWindow? {
        for window in NSApp.orderedWindows { if let found = windows.first(where: { $0.window === window }) { return found } }
        return windows.last
    }
    func remember(_ window: NSWindow) {
        if !Self.isCheck, window.isVisible, !window.styleMask.contains(.fullScreen) { window.saveFrame(usingName: "Browser") }
    }
    func closed(_ window: BrowserWindow) {
        windows.removeAll { $0 === window }
        // While quitting, AppKit closes the windows too.
        if window.profile.id != nil, !isFinished { storage.forgetWindow(id: window.id) }
    }

    /// Writes everything down. The windows stay as they are, but their pages may be gone from them.
    func finish() async {
        for window in windows { await window.keepEverything() }
        isFinished = true
        storage.flush()
    }
    private var isFinished = false
}
