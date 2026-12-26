import AppKit
import BrowserCore

/// Everything that is open: the windows, the profiles in use, and the database behind them.
final class Session {
    let storage: Storage
    let downloads = Downloads()
    let updater: Updater?
    let profiles: Profiles
    let syncer: Syncer
    let folder: URL
    private(set) var windows: [BrowserWindow] = []
    private var used: [Int64: OpenProfile] = [:]
    /// Shared by all private windows and gone with the last one.
    private weak var privateProfile: OpenProfile?
    private var nextTab: UInt64
    private var nextWindow: Int64 = 1

    init(folder: URL, updater: Updater? = nil, server: URL? = nil) throws {
        (self.folder, self.updater) = (folder, updater)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        storage = try Storage.open(path: folder.appending(path: "browser.db").path)
        nextTab = try storage.nextTab()
        profiles = try Profiles(storage: storage, folder: folder)
        syncer = Syncer(storage: storage, folder: folder, server: server)
        syncer.onChange = { [weak self] in self?.show(fromElsewhere: $0) }
        profiles.onChange = { [weak self] in self?.windows.forEach { $0.showProfile() } }
    }
    static let isCheck = CommandLine.arguments.contains { $0.hasPrefix("--check") }

    func newTabID() -> UInt64 {
        defer { nextTab += 1 }
        return nextTab
    }

    var spares: [OpenProfile] { Array(used.values) + [privateProfile].compactMap(\.self) }

    func profile(_ info: Profile) -> OpenProfile {
        if let open = used[info.id] { return open }
        let new = OpenProfile(info, storage: storage, folder: folder)
        new.extensions?.windows = { [weak self] in
            guard let self else { return [] }
            let mine = windows.filter { $0.profile.id == info.id }, order = NSApp.orderedWindows
            return mine.sorted { (order.firstIndex(of: $0.window) ?? .max) < (order.firstIndex(of: $1.window) ?? .max) }
        }
        new.extensions?.openWindow = { [weak self] in self?.newWindow() }
        used[info.id] = new
        return new
    }

    /// What would be lost if the app quit now, or nothing.
    var unfinished: String? {
        if downloads.isRunning { return String(localized: "Downloads that are still running will be stopped.") }
        return windows.contains { $0.profile.id == nil } ? String(localized: "Private windows will be closed.") : nil
    }

    func followSettings() { windows.forEach { $0.followSettings() } }
    func bookmarksChanged() {
        windows.forEach { $0.bookmarksChanged() }
        syncer.bookmarksChanged()
    }
    /// What another device has changed.
    private func show(fromElsewhere hasProfiles: Bool) {
        if hasProfiles { profiles.read() }
        windows.forEach { $0.bookmarksChanged() }
    }
    func historyChanged() { windows.forEach { $0.home?.refresh() } }
    /// The profile of the window in front. If that is private or there is none, the one used last.
    var current: Profile { profiles[front?.profile.id] ?? profiles[last] ?? profiles.all[0] }
    var currentProfile: OpenProfile { profile(current) }
    private var last: Int64? = isCheck ? nil : UserDefaults.standard.object(forKey: "lastProfile") as? Int64
    func used(_ profile: OpenProfile) {
        guard let id = profile.id, id != last else { return }
        last = id
        if !Self.isCheck { UserDefaults.standard.set(id, forKey: "lastProfile") }
    }
    /// Goes to a window of this profile, or opens one.
    func show(_ info: Profile) {
        guard let window = front(of: info.id) else { newWindow(in: info); return }
        if window.window.isMiniaturized { window.window.deminiaturize(nil) }
        if !Self.isCheck { window.window.makeKeyAndOrderFront(nil) }
    }
    func front(of profile: Int64?) -> BrowserWindow? {
        let order = NSApp.orderedWindows
        return windows.filter { $0.profile.id == profile }.min { (order.firstIndex(of: $0.window) ?? .max) < (order.firstIndex(of: $1.window) ?? .max) }
    }
    /// Closes everything of this profile, so that its data can be deleted.
    func close(_ info: Profile) {
        for window in windows where window.profile.id == info.id { window.window.close() }
        used.removeValue(forKey: info.id)?.extensions?.stop()
        if last == info.id { last = nil }
    }

    // MARK: Windows

    /// For starting without the windows from the last time.
    func forgetWindows() { for saved in (try? storage.windows()) ?? [] { storage.forgetWindow(id: saved.id) } }

    /// The windows from the last time. False if there were none.
    func restore() -> Bool {
        for saved in (try? storage.windows()) ?? [] where !saved.tabs.isEmpty {
            nextWindow = max(nextWindow, saved.id + 1)
            add(BrowserWindow(id: saved.id, session: self, profile: profile(profiles[saved.profile] ?? profiles.all[0]), saved: saved))
        }
        return !windows.isEmpty
    }

    @discardableResult func newWindow(isPrivate: Bool = false, in info: Profile? = nil) -> BrowserWindow {
        let profile: OpenProfile
        if isPrivate {
            profile = privateProfile ?? OpenProfile(marks: currentProfile.core)
            privateProfile = profile
        } else { profile = self.profile(info ?? current) }
        defer { nextWindow += 1 }
        return add(BrowserWindow(id: nextWindow, session: self, profile: profile))
    }

    /// For a tab that leaves another one.
    func newWindow(for guest: BrowserWindow.Guest, _ saved: SavedWindow) -> BrowserWindow {
        defer { nextWindow += 1 }
        return add(BrowserWindow(id: nextWindow, session: self, profile: guest.from.profile, saved: saved, guest: guest))
    }

    @discardableResult private func add(_ new: BrowserWindow) -> BrowserWindow {
        // Where the last one was, or a step below another one that is open.
        if !new.window.setFrameUsingName("Browser") { new.window.center() }
        if let front = front?.window { new.window.cascadeTopLeft(from: front.cascadeTopLeft(from: .zero)) }
        windows.append(new)
        if Self.isCheck { new.window.orderBack(nil) } else { new.window.makeKeyAndOrderFront(nil) }
        return new
    }

    /// The windows of another browser, all tabs but the first asleep. Leaves out those that are open here already.
    func open(_ groups: [TabGroup], in info: Profile) -> (tabs: Int, windows: Int) {
        var known = Set(windows.filter { $0.profile.id == info.id }.flatMap(\.tabs).compactMap { $0.url?.absoluteString })
        let now = Int64(Date.now.timeIntervalSince1970), before = windows.count
        var count = 0
        for group in groups {
            // The same page can be open twice there, and then is here, too.
            let tabs = group.tabs.filter { !known.contains($0.url) }.map { SavedTab(id: newTabID(), url: $0.url, title: $0.title, pinned: $0.pinned, lastSeen: now) }
            guard !tabs.isEmpty else { continue }
            known.formUnion(tabs.map(\.url))
            let first = tabs.first { !$0.pinned } ?? tabs[0]
            add(BrowserWindow(id: nextWindow, session: self, profile: profile(info), saved: SavedWindow(id: nextWindow, profile: info.id, selected: first.id, tabs: tabs)))
            nextWindow += 1
            count += tabs.count
        }
        return (count, windows.count - before)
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
