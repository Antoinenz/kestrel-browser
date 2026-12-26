import AppKit
import BrowserCore
import SecurityInterface
import UniformTypeIdentifiers
import WebKit

/// One window: its tabs, and which page is seen. The core's tab list keeps the order and the selection.
final class BrowserWindow: NSObject, NSWindowDelegate, NSMenuItemValidation {
    let id: Int64
    let session: Session
    let profile: OpenProfile
    let window: NSWindow
    let omnibox: Omnibox
    let area = PageArea()
    let find = FindBar()
    private let list: TabList
    private var all: [UInt64: Tab] = [:]
    private(set) var tabs: [Tab] = []
    private(set) var selected: Tab?
    /// Closed tabs, asleep, for opening them again. The core remembers as many.
    private var closed: [UInt64] = []
    private(set) lazy var strip = TabStrip(browser: self)
    private lazy var bar = Toolbar(browser: self)
    var root: RootView? { window.contentView as? RootView }
    /// One for all empty tabs.
    private lazy var newTabPage: NSView = profile.id == nil ? PrivatePage() : HomePage(browser: self)
    var home: HomePage? { newTabPage as? HomePage }
    private lazy var message = MessagePage(retry: { [weak self] in self?.selected?.reload() }, goOn: #selector(visitAnyway), showCertificate: #selector(showCertificate))
    private var leaving: [UInt64: Task<Void, Never>] = [:]
    private var saving: Task<Void, Never>?

    /// With `guest`, a tab moves here from another window. It is the only one in `saved`.
    init(id: Int64, session: Session, profile: OpenProfile, saved: SavedWindow? = nil, guest: Guest? = nil) {
        (self.id, self.session, self.profile) = (id, session, profile)
        omnibox = Omnibox(core: profile.core, icons: profile.icons, isPrivate: profile.id == nil)
        list = saved.map { TabList.restore(window: $0) } ?? TabList()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 820),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 480, height: 320)
        // Private windows are always dark, so nobody takes one for another window.
        if profile.id == nil { window.appearance = NSAppearance(named: .darkAqua) }
        let root = RootView(strip: strip, bar: bar, content: area, find: find, list: omnibox.list, card: strip.card)
        root.makeMenu = { [weak self] in self?.menu() ?? NSMenu() }
        window.contentView = root
        placeTabs()
        window.delegate = self
        omnibox.onGo = { [weak self] url, inNewTab in
            guard let self else { return }
            if inNewTab { open(URLRequest(url: url), from: selected, select: false) } else { go(to: url) }
        }
        omnibox.openTabs = { [weak self] in
            guard let self else { return [] }
            return session.windows.filter { $0.profile === self.profile }.flatMap(\.tabs).filter { $0 !== self.selected && $0.url != nil }
        }
        omnibox.onSwitch = { [weak self] in self?.goToTab($0) }
        omnibox.onLeave = { [weak self] in self?.focusPage() }
        find.page = { [weak self] in self?.selected?.trouble == nil ? self?.selected?.webView : nil }
        find.onClose = { [weak self] in self?.focusPage() }
        area.onTouch = { [weak self] in
            guard let self, let selected else { return }
            if selected.isReady { area.uncover() } else { selected.hurry() }
        }
        session.downloads.onChange[id] = { [weak self] in self?.bar.showDownloads() }
        session.updater?.onChange[id] = { [weak self] in self?.bar.showUpdate() }

        profile.extensions?.controller.didOpenWindow(self)
        let now = Date.now.timeIntervalSince1970
        for tab in saved?.tabs ?? [] {
            all[tab.id] = guest?.tab ?? Tab(id: tab.id, owner: self, url: URL(string: tab.url), title: tab.title, pinned: tab.pinned, idle: now - Double(tab.lastSeen))
        }
        guest?.tab.owner = self
        if all.isEmpty { newTab(nil) } else { follow(guest) }
    }

    private func focusPage() { if let view = selected?.webView { window.makeFirstResponder(view) } }
    func webView(for url: URL) -> WKWebView { profile.webView(size: area.bounds.size, for: url) }

    // MARK: Tabs

    /// A tab on its way to another window, and where it was.
    typealias Guest = (tab: Tab, from: BrowserWindow, index: Int)

    /// Shows what the tab list says, after any change to it.
    private func follow(_ guest: Guest? = nil) {
        let before = tabs, last = selected
        tabs = list.order().compactMap { place in
            let tab = all[place.id]
            tab?.isPinned = place.pinned
            return tab
        }
        defer { tellExtensions(before, last, guest) }
        let next = list.selected().flatMap { all[$0] }
        if let next, next !== selected { show(next) } else { strip.reload() }
        saveSoon()
    }

    /// Focus first, draw second: when this returns, the next key press goes to the address field.
    @objc func newTab(_ sender: Any?) {
        list.open(id: make().id, from: nil, select: true)
        follow()
    }
    func openTab(after tab: Tab) {
        guard let index = tabs.firstIndex(of: tab) else { return }
        let new = make()
        list.open(id: new.id, from: nil, select: true)
        list.moveTo(id: new.id, to: UInt32(index + 1))
        follow()
    }
    private func make() -> Tab {
        let tab = Tab(id: session.newTabID(), owner: self)
        all[tab.id] = tab
        return tab
    }

    @discardableResult func open(_ request: URLRequest, from tab: Tab?, select: Bool) -> Tab {
        let new = make()
        new.load(request)
        list.open(id: new.id, from: tab?.id, select: select)
        follow()
        return new
    }
    /// A tab that a page opened itself.
    func adopt(_ view: WKWebView, from tab: Tab, select: Bool) {
        let new = make()
        new.adopt(view)
        list.open(id: new.id, from: tab.id, select: select)
        follow()
    }

    func select(_ tab: Tab) {
        list.select(id: tab.id)
        follow()
    }
    /// One that is open already, maybe in another window. The empty tab it was looked for in is not needed any more.
    private func goToTab(_ id: UInt64) {
        guard let window = session.windows.first(where: { $0.all[id] != nil && $0.profile === profile }), let tab = window.all[id] else { return }
        let empty = selected?.url == nil ? selected : nil
        window.select(tab)
        if !Session.isCheck { window.window.makeKeyAndOrderFront(nil) }
        if let empty, tabs.count > 1 { close(empty) }
    }
    func move(_ tab: Tab, to index: Int) {
        list.moveTo(id: tab.id, to: UInt32(index))
        follow()
    }
    func pin(_ tab: Tab, _ pinned: Bool) {
        list.pin(id: tab.id, pinned: pinned)
        follow()
    }

    /// The page comes along as it is, so what plays goes on playing.
    @discardableResult func moveToNewWindow(_ tab: Tab) -> BrowserWindow? {
        guard tabs.count > 1, let index = tabs.firstIndex(of: tab) else { return nil }
        let guest = (tab, self, index), saved = saved([tab], selected: tab)
        // The list only remembers closed tabs that have an address.
        list.update(id: tab.id, url: "", title: "")
        list.close(id: tab.id)
        all[tab.id] = nil
        follow(guest)
        let new = session.newWindow(for: guest, saved)
        // In this order, or what brings the page back would be deleted with the tab.
        new.save()
        save()
        return new
    }

    /// Several at once. None of them is shown on the way, which would wake it.
    func close(_ others: [Tab], keeping tab: Tab) {
        if let selected, others.contains(selected) { select(tab) }
        others.forEach { close($0) }
    }
    func close(_ tab: Tab) {
        guard tabs.contains(tab) else { return }
        if tabs.count == 1 { return window.performClose(nil) }
        list.close(id: tab.id)
        follow()
        guard tab.url != nil else {
            tab.drop()
            all[tab.id] = nil
            return
        }
        closed.append(tab.id)
        if closed.count > 50 { all[closed.removeFirst()] = nil }
        home?.refresh()
        tab.webView?.pauseAllMediaPlayback(completionHandler: nil)
        Task {
            await leaving[tab.id]?.value
            await within(.milliseconds(500)) { await tab.note() }
            // It may have been opened again already, and even be in another window.
            guard !tabs.contains(tab), tab.owner === self else { return }
            tab.webView?.removeFromSuperview()
            tab.cancelWake()
            tab.sleep()
            tab.picture = nil
        }
    }
    @objc func reopenTab(_ sender: Any?) {
        guard let id = list.reopen() else { return }
        closed.removeAll { $0 == id }
        follow()
    }
    /// The last first.
    var closedTabs: [Tab] { closed.reversed().compactMap { all[$0] } }
    /// Opens a closed tab again in place of the empty one.
    func reopen(_ tab: Tab) {
        let empty = selected
        guard list.reopenOne(id: tab.id) else { return }
        closed.removeAll { $0 == tab.id }
        follow()
        if let empty, empty.url == nil { close(empty) }
    }

    private func show(_ tab: Tab) {
        let old = selected
        selected = tab
        omnibox.dismiss()
        find.close()
        if let picture = tab.picture, tab.url != nil, tab.trouble == nil {
            // The picture goes out first. Making a web view takes several frames, and WebKit holds back
            // the window's drawing while a page returns to it.
            area.show(nil, cover: picture)
            strip.reload()
            CATransaction.flush()
        }
        tab.wake()
        showSelected()
        if let old { leave(old) }
        strip.reload()
    }

    private func showSelected() {
        guard let selected else { return }
        let view = selected.webView
        if let trouble = selected.trouble {
            let isChanged = if case .failed(let url, _, let trust?) = trouble { profile.certificates.isNew(trust, at: Certificates.place(url)) } else { false }
            message.show(trouble, isChanged: isChanged)
            area.show(message, cover: nil)
        } else {
            area.show(view ?? newTabPage, cover: view == nil ? nil : selected.picture)
            message.removeFromSuperview()
        }
        if view != nil || selected.trouble != nil { newTabPage.removeFromSuperview() }
        if selected.isReady { uncoverWhenPainted(selected) }
        update(selected)
        window.makeFirstResponder(selected.trouble != nil ? message : view ?? omnibox.field)
        // Later, and only what has changed.
        home?.refresh()
    }

    private func update(_ tab: Tab) {
        omnibox.show(tab.url)
        bar.update(for: tab)
        window.title = tab.title
    }

    /// Even a page that never slept can need a frame or two to paint when it comes back to the window.
    private func uncoverWhenPainted(_ tab: Tab) {
        guard tab.picture != nil, let view = tab.webView else { return }
        Task {
            await within(.seconds(1)) { _ = try? await view.callAsyncJavaScript(Place.twoFrames, contentWorld: .defaultClient) }
            if tab === selected, tab.isReady { area.uncover() }
        }
    }

    /// The old page stays underneath until its picture is taken.
    private func leave(_ tab: Tab) {
        guard let view = tab.webView, tabs.contains(tab) else { return }
        leaving[tab.id] = Task {
            defer { leaving[tab.id] = nil; packOldPictures() }
            // A page that hangs never answers.
            await within(.seconds(2)) {
                await tab.note()
                if tab.isReady, let image = await Picture.take(of: view), let picture = await Picture.prepare(image) { tab.picture = picture }
            }
            // It may be in another window by now.
            guard tab !== selected, tab.owner === self else { return }
            view.removeFromSuperview()
            keep(tab)
        }
    }

    /// The last three tabs keep a picture that can be shown at once.
    private func packOldPictures() {
        for tab in tabs.sorted(by: { $0.lastSeen > $1.lastSeen }).dropFirst(3) where tab !== selected {
            if let picture = tab.picture, !picture.isPacked { Task { await picture.pack() } }
        }
    }

    /// The pointer rests on this tab, so a switch is likely. Wakes it behind the current page.
    func prepare(_ tab: Tab) {
        if let picture = tab.picture { Task { await picture.unpack() } }
        guard tab.isAsleep, tab.trouble == nil, tab !== selected else { return }
        for other in tabs where other !== tab && other !== selected && !other.isReady { other.cancelWake() }
        tab.wake()
        if let view = tab.webView { area.hideBehind(view) }
        strip.reload()
    }

    func sleep(_ list: [Tab]) async {
        for tab in list where tab.webView != nil {
            if tab === selected, let next = tabs.first(where: { $0 !== tab }) { select(next) }
            guard tab !== selected else { continue }
            await leaving[tab.id]?.value
            guard tab.webView != nil, tab !== selected, tabs.contains(tab) else { continue }
            if tab.picture == nil {
                await within(.seconds(2)) { if let image = await Picture.take(of: tab.webView!) { tab.picture = await Picture.prepare(image) } }
            }
            guard tab !== selected, tabs.contains(tab) else { continue }
            tab.sleep()
            keep(tab)
        }
    }

    // MARK: Extensions

    /// What changed in the tabs since the last time.
    private func tellExtensions(_ before: [Tab], _ last: Tab?, _ guest: Guest?) {
        guard let extensions = profile.extensions?.controller else { return }
        let (now, then) = (Set(tabs), Set(before))
        for tab in before where !now.contains(tab) && tab !== guest?.tab { extensions.didCloseTab(tab, windowIsClosing: false) }
        for tab in tabs where !then.contains(tab) {
            if let guest { extensions.didMoveTab(tab, from: guest.index, in: guest.from) } else { extensions.didOpenTab(tab) }
        }
        for (new, old) in zip(tabs.filter(then.contains), before.filter(now.contains)) where new !== old {
            if let from = before.firstIndex(of: new) { extensions.didMoveTab(new, from: from, in: self) }
        }
        guard let selected, selected !== last else { return }
        extensions.didActivateTab(selected, previousActiveTab: last.flatMap { tabs.contains($0) ? $0 : nil })
        extensions.didSelectTabs([selected])
        showExtensions()
    }
    func showExtensions() { bar.showExtensions() }
    func showProfile() { bar.showProfile() }
    /// Where the popup of this extension belongs.
    func button(for id: String) -> NSView { bar.button(for: id) }

    // MARK: What tabs tell

    func tabChanged(_ tab: Tab) {
        guard tabs.contains(tab) else { return }
        profile.extensions?.controller.didChangeTabProperties([.title, .URL, .loading], for: tab)
        list.update(id: tab.id, url: tab.url?.absoluteString ?? "", title: tab.title)
        strip.reload()
        if tab === selected { update(tab) }
        saveSoon()
    }
    /// Its page can be seen now.
    func tabReady(_ tab: Tab) {
        if tab === selected { area.uncover() } else { tab.webView?.removeFromSuperview() }
        strip.reload()
    }
    /// It changed between a page and a message.
    func tabTurned(_ tab: Tab) {
        if tab === selected { showSelected() }
        tabChanged(tab)
    }

    func go(to url: URL) {
        guard let selected else { return }
        selected.load(URLRequest(url: url))
        showSelected()
        strip.reload()
    }

    // MARK: Saving

    func storedPage(of tab: Tab) -> SavedPage? { session.storage.state(tab: tab.id).flatMap(SavedPage.init) }

    private func saveSoon() {
        guard profile.id != nil, saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.save() }
        }
    }
    private func save() {
        saving?.cancel()
        saving = nil
        guard profile.id != nil, !tabs.isEmpty else { return }
        // The text of a source is only in memory.
        session.storage.saveWindow(window: saved(tabs.filter { $0.url?.scheme != PageSource.scheme }, selected: selected))
    }
    private func saved(_ tabs: [Tab], selected: Tab?) -> SavedWindow {
        let (now, unix) = (CACurrentMediaTime(), Date.now.timeIntervalSince1970)
        return SavedWindow(id: id, profile: profile.id ?? 0, selected: selected?.id, tabs: tabs.map {
            SavedTab(id: $0.id, url: $0.url?.absoluteString ?? "", title: $0.url == nil ? "" : $0.title, pinned: $0.isPinned, lastSeen: Int64(unix - now + $0.lastSeen))
        })
    }
    /// Writes down what brings this tab's page back.
    private func keep(_ tab: Tab) {
        guard profile.id != nil, tabs.contains(tab), let data = tab.state else { return }
        if saving != nil { save() }
        session.storage.saveState(tab: tab.id, data: data)
    }
    /// Before quitting.
    func keepEverything() async {
        guard profile.id != nil else { return }
        if let selected, selected.webView != nil {
            await within(.milliseconds(500)) { await selected.note() }
            selected.webView?.removeFromSuperview()
        }
        save()
        for tab in tabs where tab.webView != nil { keep(tab) }
    }

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        saving?.cancel()
        session.downloads.onChange[id] = nil
        session.updater?.onChange[id] = nil
        if let extensions = profile.extensions?.controller {
            for tab in tabs { extensions.didCloseTab(tab, windowIsClosing: true) }
            extensions.didCloseWindow(self)
        }
        for tab in all.values { tab.drop() }
        (all, tabs, selected) = ([:], [], nil)
        // AppKit can keep the window for a moment longer than this object, and must not lay out views that need it.
        window.contentView = NSView()
        session.closed(self)
    }
    func windowDidResignKey(_ notification: Notification) { bar.needsLayout = true }
    func windowDidBecomeKey(_ notification: Notification) {
        bar.needsLayout = true
        session.used(profile)
        home?.refresh()
        profile.extensions?.controller.didFocusWindow(self)
    }
    func windowDidResize(_ notification: Notification) { session.remember(window) }
    func windowDidMove(_ notification: Notification) { session.remember(window) }
    func windowWillEnterFullScreen(_ notification: Notification) { fullScreen(true) }
    func windowWillExitFullScreen(_ notification: Notification) { fullScreen(false) }
    private func fullScreen(_ isOn: Bool) {
        strip.isFullScreen = isOn
        root?.isFullScreen = isOn
    }

    // MARK: Menu actions

    @objc func duplicateTab(_ sender: Any?) { if let selected { duplicate(selected) } }
    func duplicate(_ tab: Tab) { if let url = tab.url { open(URLRequest(url: url), from: tab, select: true).source = tab.source } }
    @objc func closeTab(_ sender: Any?) { if let selected { close(selected) } }
    @objc func openLocation(_ sender: Any?) { window.makeFirstResponder(omnibox.field) }
    @objc func findInPage(_ sender: Any?) { find.open() }
    @objc func findNext(_ sender: Any?) { if find.isHidden { find.open() } else { find.forward() } }
    @objc func findPrevious(_ sender: Any?) { if find.isHidden { find.open() } else { find.back() } }
    @objc func reloadPage(_ sender: Any?) { selected?.reload() }
    @objc func reloadFresh(_ sender: Any?) { selected?.reload(isFresh: true) }
    /// Only the copies of this site go. What it knows about the user stays.
    func reloadWithoutCopies(_ tab: Tab) async {
        if let host = tab.url?.host() { await profile.deleteCopies(of: host) }
        tab.reload(isFresh: true)
    }
    @objc func reloadOrStop(_ sender: Any?) { if selected?.isLoading == true { stopPage(sender) } else { reloadPage(sender) } }
    @objc func stopPage(_ sender: Any?) { selected?.webView?.stopLoading() }
    @objc func pageBack(_ sender: Any?) { if !opens(selected?.pagesBefore.first, sender) { selected?.goBack() } }
    @objc func pageForward(_ sender: Any?) { if !opens(selected?.pagesAfter.first, sender) { selected?.webView?.goForward() } }
    /// A click with Command opens a new tab. With the keyboard, Command is part of the shortcut.
    private func opens(_ page: WKBackForwardListItem?, _ sender: Any?) -> Bool {
        guard sender is NSButton, NSApp.currentEvent?.modifierFlags.contains(.command) == true, let page else { return false }
        go(to: page, inNewTab: true)
        return true
    }
    func go(to page: WKBackForwardListItem, inNewTab: Bool) {
        if inNewTab { open(URLRequest(url: page.url), from: selected, select: false) } else { selected?.go(to: page) }
    }
    @objc func nextTab(_ sender: Any?) { list.step(by: 1); follow() }
    @objc func previousTab(_ sender: Any?) { list.step(by: -1); follow() }
    @objc func pinTab(_ sender: Any?) { if let selected { pin(selected, !selected.isPinned) } }
    @objc func sleepTab(_ sender: Any?) { if let selected { Task { await sleep([selected]) } } }
    @objc func sleepOthers(_ sender: Any?) { Task { await sleep(tabs.filter { $0 !== selected }) } }
    @objc func selectNumber(_ sender: NSMenuItem) {
        if sender.tag == 9, let last = tabs.last { select(last) } else if tabs.indices.contains(sender.tag - 1) { select(tabs[sender.tag - 1]) }
    }
    @objc func zoomIn(_ sender: Any?) { zoom { $0 * 1.1 } }
    @objc func zoomOut(_ sender: Any?) { zoom { $0 / 1.1 } }
    @objc func zoomReset(_ sender: Any?) { zoom { _ in 1 } }
    private func zoom(_ change: (CGFloat) -> CGFloat) {
        guard let selected else { return }
        let new = min(max(change(selected.zoom), 0.3), 5)
        selected.zoom = abs(new - 1) < 0.02 ? 1 : new
    }

    var isBookmarked: Bool { (selected?.url).map { profile.marks.isBookmarked(url: $0.absoluteString) } ?? false }
    @objc func bookmarkPage(_ sender: Any?) {
        guard let selected, let url = selected.url?.absoluteString else { return }
        if isBookmarked { profile.marks.forgetBookmark(url: url, folder: nil) } else { profile.marks.saveBookmark(url: url, title: selected.title) }
        session.bookmarksChanged()
    }
    /// Those with a page.
    private var pages: [(url: String, title: String)] { tabs.compactMap { tab in tab.url.map { ($0.absoluteString, tab.title) } } }
    @objc func bookmarkAll(_ sender: Any?) {
        let name = NSTextField(string: String(localized: "Tabs from \(Date.now.formatted(date: .abbreviated, time: .omitted))"))
        name.frame = NSRect(x: 0, y: 0, width: 230, height: 24)
        let alert = NSAlert()
        alert.messageText = String(localized: "Bookmark \(pages.count) tabs")
        alert.informativeText = String(localized: "They go into a new folder with this name.")
        alert.accessoryView = name
        alert.window.initialFirstResponder = name
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        Task { if await alert.beginSheetModal(for: window) == .alertFirstButtonReturn { saveBookmarks(in: name.stringValue) } }
    }
    private func saveBookmarks(in name: String) {
        let name = name.split(whereSeparator: \.isNewline).joined(separator: " "), known = Set(Shelf(profile.marks.bookmarks()).folders.map(\.name))
        guard !name.isEmpty else { return }
        let folder = known.contains(name) ? (2...).lazy.map { "\(name) \($0)" }.first { !known.contains($0) }! : name
        // One second apart, because bookmarks are kept in the order of their time.
        let pages = pages, start = Int64(Date.now.timeIntervalSince1970) - Int64(pages.count)
        for (i, page) in pages.enumerated() {
            profile.marks.changeBookmark(page: KeptPage(url: page.url, title: page.title, time: start + Int64(i), folder: folder), title: page.title, folder: folder)
        }
        session.bookmarksChanged()
    }
    func bookmarksChanged() {
        bar.showStar()
        home?.bookmarksChanged()
    }
    func followSettings() {
        bar.followSettings()
        omnibox.followSettings()
        area.followSettings()
        home?.refresh()
        placeTabs()
    }
    private func placeTabs() {
        strip.isAtSide = Settings.hasTabsAtSide
        root?.side = Settings.hasTabsAtSide ? Settings.sideWidth : nil
    }

    /// The checks have their own.
    static var clipboard = NSPasteboard.general
    @objc func copyLink(_ sender: Any?) { copy(selected?.url) }
    func copy(_ url: URL?) {
        guard let url else { return }
        Self.clipboard.clearContents()
        // As an address for apps that know links, and as text for all others.
        Self.clipboard.writeObjects([url as NSURL])
        Self.clipboard.setString(url.absoluteString, forType: .string)
    }
    /// The page with its pictures, in one file. A PDF or a picture is downloaded again as it is.
    @objc func savePage(_ sender: Any?) {
        guard let tab = selected, let view = tab.webView, let url = tab.url else { return }
        if tab.isDocument { return download(url) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.webArchive]
        panel.nameFieldStringValue = tab.title.replacing("/", with: "-").replacing(":", with: "-")
        Task {
            guard await panel.beginSheetModal(for: window) == .OK, let file = panel.url else { return }
            do {
                let data = try await withCheckedThrowingContinuation { done in view.createWebArchiveData { done.resume(with: $0) } }
                try data.write(to: file, options: .atomic)
            } catch { _ = await NSAlert(error: error).beginSheetModal(for: window) }
        }
    }
    func download(_ url: URL) {
        guard let view = selected?.webView else { return }
        Task { session.downloads.add(await view.startDownload(using: URLRequest(url: url))) }
    }
    /// There is no public way to open it, only the item in WebKit's own menu.
    @objc func showInspector(_ sender: Any?) {
        guard let view = selected?.webView, view.responds(to: Selector(("_inspector"))), let inspector = view.value(forKey: "_inspector") as? NSObject,
              inspector.responds(to: Selector(("show"))) else { return }
        inspector.perform(Selector(("show")))
    }
    @objc func visitAnyway(_ sender: Any?) { selected?.trustServer() }
    @objc func showCertificate(_ sender: Any?) {
        var trust = selected?.webView?.serverTrust
        if case .failed(_, _, let refused?) = selected?.trouble { trust = refused }
        guard let trust else { return }
        SFCertificateTrustPanel.shared().beginSheet(for: window, modalDelegate: nil, didEnd: nil, contextInfo: nil, trust: trust, message: selected?.url?.host() ?? "")
    }

    @objc func printPage(_ sender: Any?) {
        guard let view = selected?.webView else { return }
        let print = view.printOperation(with: .shared)
        print.view?.frame = view.bounds
        print.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let view = selected?.webView
        switch item.action {
        case #selector(findInPage), #selector(findNext), #selector(findPrevious): return view != nil && selected?.trouble == nil
        case #selector(showInspector), #selector(savePage): return view != nil && selected?.trouble == nil
        case #selector(viewSource): return PageSource.isThere && view != nil && selected?.trouble == nil && selected?.isDocument == false && selected?.source?.url != selected?.url
        case #selector(bookmarkAll): return pages.count > 1
        case #selector(copyLink), #selector(duplicateTab): return selected?.url != nil
        case #selector(deleteData): return profile.id != nil
        case #selector(bookmarkPage):
            item.title = isBookmarked ? String(localized: "Remove Bookmark") : Command.bookmark.title
            return selected?.url != nil
        case #selector(reloadPage), #selector(reloadFresh), #selector(printPage), #selector(zoomIn), #selector(zoomOut), #selector(zoomReset): return selected?.url != nil
        case #selector(stopPage): return view?.isLoading ?? false
        case #selector(pageBack): return selected?.canGoBack ?? false
        case #selector(pageForward): return view?.canGoForward ?? false
        case #selector(reopenTab): return !closed.isEmpty
        case #selector(sleepTab), #selector(sleepOthers): return tabs.count > 1
        case #selector(pinTab):
            item.title = selected?.isPinned == true ? String(localized: "Unpin Tab") : String(localized: "Pin Tab")
            return true
        default: return true
        }
    }
}

/// Waits for the work, but no longer than this. The work itself goes on.
func within(_ time: Duration, _ work: @escaping () async -> Void) async {
    await withCheckedContinuation { done in
        var isWaiting = true
        let finish = { if isWaiting { isWaiting = false; done.resume() } }
        Task { await work(); finish() }
        Task { try? await Task.sleep(for: time); finish() }
    }
}
