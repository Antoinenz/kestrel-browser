import AppKit

/// The menus of one window. The three dots, a right click on an empty place and a right click on a page all lead here.
extension BrowserWindow {
    /// Everything, in the order Helium and Chrome have it.
    func menu() -> NSMenu {
        let menu = NSMenu()
        if session.updater?.ready != nil {
            let update = NSMenuItem.action(String(localized: "Relaunch to Update")) { (NSApp.delegate as? AppDelegate)?.relaunchToUpdate(nil) }
            update.image = .menu("arrow.up.circle")
            menu.items = [update, .separator()]
        }
        menu.items += windowItems + [.separator()] + libraryItems + [Command.deleteData.item(for: self), .separator()]
        let zoom = NSMenuItem()
        zoom.view = ZoomRow(browser: self)
        menu.items += [zoom, .separator(), Command.print.item(for: self), Command.find.item(for: self),
                       .holder(String(localized: "Save and Share"), "square.and.arrow.up", NSMenu([Command.save.item(for: self), Command.copyLink.item(for: self)] + shareItem)),
                       .holder(String(localized: "More Tools"), "wrench.and.screwdriver", NSMenu([
                           Command.duplicateTab.item(for: self), Command.pinTab.item(for: self), .separator(),
                           Command.sleepTab.item(for: self), Command.sleepOthers.item(for: self), .separator(), Command.inspector.item(for: self),
                       ])),
                       .separator(),
                       .holder(String(localized: "Help"), "questionmark.circle", NSMenu([Command.updates, .changes, .problem].map { $0.item(for: self) })),
                       Command.settings.item(for: self)]
        return menu
    }

    /// For a right click on the page itself. What is under the pointer has its own items (PageView).
    func pageMenu() -> [NSMenuItem] {
        // Like Helium, only what can be done.
        let moves = (selected?.canGoBack == true ? [Command.back] : []) + (selected?.webView?.canGoForward == true ? [.forward] : []) + [.reload]
        return moves.map { $0.item(for: self) } + [.separator()]
            + [Command.bookmark, .save, .print].map { $0.item(for: self) } + [.separator()]
            + windowItems + [.separator()] + libraryItems + [.separator(), Command.settings.item(for: self), .separator()]
    }

    private var windowItems: [NSMenuItem] { [Command.newTab, .newWindow, .newPrivateWindow].map { $0.item(for: self) } }
    private var libraryItems: [NSMenuItem] {
        [.holder(String(localized: "History"), "clock", NSMenu([Command.history.item(for: self), Command.reopenTab.item(for: self)] + historyItems)),
         .holder(String(localized: "Downloads"), "arrow.down.circle", session.downloads.menu()),
         .holder(String(localized: "Bookmarks"), "star", NSMenu([Command.bookmark.item(for: self), Command.bookmarks.item(for: self)] + bookmarkItems)),
         Command.extensions.item(for: self)]
    }
    private var shareItem: [NSMenuItem] { (selected?.url).map { [NSSharingServicePicker(items: [$0]).standardShareMenuItem] } ?? [] }

    /// The last pages, after a line. Also for the menu bar.
    var historyItems: [NSMenuItem] {
        let pages = profile.core.recentPages(text: "", limit: 12)
        return pages.isEmpty ? [] : [.separator()] + items(for: pages.map { ($0.url, $0.title) })
    }
    var bookmarkItems: [NSMenuItem] {
        let shelf = items(in: Shelf(profile.marks.bookmarks()))
        return shelf.isEmpty ? [] : [.separator()] + shelf
    }
    private func items(in shelf: Shelf) -> [NSMenuItem] {
        shelf.folders.map { folder in
            .late(folder.name, "folder") { [weak self] in
                guard let self else { return [] }
                let all = NSMenuItem.action(String(localized: "Open All in New Tabs")) { [weak self] in
                    for page in folder.pages { if let url = URL(string: page.url) { self?.open(URLRequest(url: url), from: nil, select: false) } }
                }
                return items(in: folder) + (folder.pages.count > 1 ? [.separator(), all] : [])
            }
        } + items(for: shelf.pages.map { ($0.url, $0.title) })
    }
    private func items(for pages: [(url: String, title: String)]) -> [NSMenuItem] {
        pages.compactMap { page in
            guard let url = URL(string: page.url) else { return nil }
            let name = page.title.isEmpty ? page.url : page.title
            let item = NSMenuItem.action(name.count > 50 ? name.prefix(49) + "…" : name) { [weak self] in
                let inNewTab = NSEvent.modifierFlags.contains(.command)
                if inNewTab { self?.open(URLRequest(url: url), from: self?.selected, select: false) } else { self?.go(to: url) }
            }
            item.image = profile.icons.icon(for: url) ?? .menu("globe")
            item.toolTip = page.url
            return item
        }
    }

    // MARK: The buttons in the toolbar

    /// What is known about the site in front, at the start of the address field.
    func siteMenu() -> NSMenu {
        let menu = NSMenu()
        guard let tab = selected, let url = tab.url else { return menu }
        menu.addItem(.sectionHeader(title: url.host() ?? url.absoluteString))
        let trust = tab.webView?.serverTrust, isStrange = url.scheme == "https" && trust.map(Certificates.isStrange) ?? false
        let isSafe = url.scheme == "https" && tab.webView?.hasOnlySecureContent != false && !isStrange
        let lock = NSMenuItem.action(isStrange ? String(localized: "Certificate Is Not Trusted") : isSafe ? String(localized: "Connection Is Encrypted") : String(localized: "Connection Is Not Encrypted")) { [weak self] in self?.showCertificate(nil) }
        lock.image = .menu(isSafe ? "lock" : "lock.open")
        lock.isEnabled = trust != nil
        menu.autoenablesItems = false
        menu.addItem(lock)
        if isStrange {
            let ask = NSMenuItem.action(String(localized: "Stop Trusting It")) { tab.distrustServer() }
            ask.image = .menu("hand.raised")
            menu.addItem(ask)
        }
        menu.addItem(.separator())
        menu.addItem(Command.copyLink.item(for: self))
        if let host = url.host(), url.scheme?.hasPrefix("http") == true {
            let clear = NSMenuItem.action(String(localized: "Delete This Site’s Data…")) { [weak self] in self?.deleteSite(host) }
            clear.image = .menu("trash")
            menu.addItem(clear)
        }
        return menu
    }

    /// Those that run, and which of them have a button of their own.
    func extensionsMenu() -> NSMenu {
        guard let extensions = profile.extensions else {
            let none = NSMenuItem(title: String(localized: "Private windows don’t use extensions"), action: nil, keyEquivalent: "")
            return NSMenu([none, .separator(), Command.extensions.item(for: self)])
        }
        let running = extensions.known.compactMap { one in extensions.running[one.id].map { (one, $0) } }
        let items = running.map { one, context in
            let item = NSMenuItem.action(one.name) { [weak self] in context.performAction(for: self?.selected) }
            item.image = extensions.icon(one, for: selected)
            return item
        }
        let pins = running.map { one, _ in
            let item = NSMenuItem.action(one.name) { extensions.setInToolbar(one.id, !one.isInToolbar) }
            item.state = one.isInToolbar ? .on : .off
            return item
        }
        let toolbar: [NSMenuItem] = pins.isEmpty ? [] : [.separator(), .holder(String(localized: "Show in Toolbar"), "pin", NSMenu(pins))]
        return NSMenu(items + toolbar + (items.isEmpty ? [] : [.separator()]) + [Command.extensions.item(for: self)])
    }

    /// The menu of a tab, which need not be the one in front.
    func menu(for tab: Tab) -> NSMenu {
        func item(_ title: String, _ symbol: String, isEnabled: Bool = true, _ run: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem.action(title, run)
            (item.image, item.isEnabled) = (.menu(symbol), isEnabled)
            return item
        }
        let hasPage = tab.url != nil, place = tabs.firstIndex(of: tab) ?? 0
        let after = tabs[min(place + 1, tabs.count)...].filter { !$0.isPinned }, others = tabs.filter { $0 !== tab && !$0.isPinned }
        let menu = NSMenu([
            Command.newTab.item(for: self), .separator(),
            item(String(localized: "Reload"), "arrow.clockwise", isEnabled: hasPage) { tab.reload() },
            item(String(localized: "Duplicate"), "plus.square.on.square", isEnabled: hasPage) { [weak self] in self?.duplicate(tab) },
            item(String(localized: "Copy Link"), "link", isEnabled: hasPage) { [weak self] in self?.copy(tab.url) },
            item(tab.isPinned ? String(localized: "Unpin Tab") : String(localized: "Pin Tab"), tab.isPinned ? "pin.slash" : "pin") { [weak self] in self?.pin(tab, !tab.isPinned) },
            .separator(),
            item(String(localized: "Sleep Tab"), "moon", isEnabled: tab.webView != nil && tabs.count > 1) { [weak self] in Task { await self?.sleep([tab]) } },
            item(String(localized: "Sleep Other Tabs"), "moon.stars", isEnabled: tabs.count > 1) { [weak self] in Task { await self?.sleep(self?.tabs.filter { $0 !== tab } ?? []) } },
            .separator(),
            item(String(localized: "Close Tab"), "xmark") { [weak self] in self?.close(tab) },
            item(String(localized: "Close Other Tabs"), "xmark.square", isEnabled: !others.isEmpty) { [weak self] in others.forEach { self?.close($0) } },
            item(String(localized: "Close Tabs After This One"), "arrow.right.to.line", isEnabled: !after.isEmpty) { [weak self] in after.forEach { self?.close($0) } },
        ])
        menu.autoenablesItems = false
        return menu
    }
}

/// `Zoom  −  100%  +  ⤢`. The menu stays open while the user tries sizes.
private final class ZoomRow: NSView {
    private weak var browser: BrowserWindow?
    private let picture = NSImageView(image: .menu("plus.magnifyingglass") ?? NSImage())
    private let label = NSTextField(labelWithString: String(localized: "Zoom")), value = NSTextField(labelWithString: "")
    private let less = IconButton("minus", String(localized: "Zoom Out")), more = IconButton("plus", String(localized: "Zoom In"))
    private let full = IconButton("arrow.up.left.and.arrow.down.right", String(localized: "Enter Full Screen"))

    init(browser: BrowserWindow) {
        self.browser = browser
        super.init(frame: NSRect(x: 0, y: 0, width: 270, height: 28))
        autoresizingMask = .width
        for text in [label, value] { text.font = .menuFont(ofSize: 0) }
        value.alignment = .center
        for (button, action) in [(less, #selector(smaller)), (more, #selector(larger)), (full, #selector(fill))] {
            (button.target, button.action) = (self, action)
        }
        for view in [picture, label, less, value, more, full] { addSubview(view) }
        show()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func show() {
        let zoom = browser?.selected?.zoom ?? 1
        value.stringValue = Double(zoom).formatted(.percent.precision(.fractionLength(0)))
        for button in [less, more] { button.isEnabled = browser?.selected?.url != nil }
    }
    @objc private func smaller() { browser?.zoomOut(nil); show() }
    @objc private func larger() { browser?.zoomIn(nil); show() }
    @objc private func fill() {
        enclosingMenuItem?.menu?.cancelTracking()
        browser?.window.toggleFullScreen(nil)
    }
    override func layout() {
        super.layout()
        let (width, h) = (bounds.width, label.intrinsicContentSize.height), y = ((bounds.height - h) / 2).rounded()
        lay(picture, 14, 6, 16, 16)
        lay(label, 36, y, width - 36 - 150, h)
        lay(less, width - 146, 1, 26, 26)
        lay(value, width - 120, y, 48, h)
        lay(more, width - 72, 1, 26, 26)
        lay(full, width - 38, 1, 26, 26)
    }
}
