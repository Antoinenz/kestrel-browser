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
        return moves.map { $0.item(for: self) } + [.separator()] + [Command.bookmark, .save, .print].map { $0.item(for: self) } + [.separator()]
    }
    /// All the rest, for the end of such a menu. Only made when the pointer gets there.
    var restItem: NSMenuItem {
        .late(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "", "ellipsis.circle") { [weak self] in
            guard let menu = self?.menu() else { return [] }
            defer { menu.removeAllItems() }
            return menu.items
        }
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
            let item = NSMenuItem.late(folder.name, "folder") { [weak self] in
                guard let self else { return [] }
                let all = NSMenuItem.action(String(localized: "Open All in New Tabs")) { [weak self] in
                    for page in folder.pages { if let url = URL(string: page.url) { self?.open(URLRequest(url: url), from: nil, select: false) } }
                }
                return items(in: folder) + (folder.pages.count > 1 ? [.separator(), all] : [])
            }
            // In line with the pages, which have icons.
            item.show(item.image)
            return item
        } + items(for: shelf.pages.map { ($0.url, $0.title) })
    }
    private func items(for pages: [(url: String, title: String)]) -> [NSMenuItem] {
        pages.compactMap { page in
            guard let url = URL(string: page.url) else { return nil }
            return item(url, page.title) { [weak self] inNewTab in
                if inNewTab { self?.open(URLRequest(url: url), from: self?.selected, select: false) } else { self?.go(to: url) }
            }
        }
    }
    /// One page. `open` is told whether Command is held down, for a new tab.
    private func item(_ url: URL, _ title: String, _ open: @escaping (Bool) -> Void) -> NSMenuItem {
        let name = title.isEmpty ? url.absoluteString : title
        let item = NSMenuItem.action(name.count > 50 ? name.prefix(49) + "…" : name) { open(NSEvent.modifierFlags.contains(.command)) }
        item.show(profile.icons.icon(for: url) ?? .menu("globe"))
        item.toolTip = url.absoluteString
        return item
    }

    // MARK: The buttons in the toolbar

    /// The pages before or after this one, the nearest first.
    func travelMenu(isBack: Bool) -> NSMenu {
        let pages = (isBack ? selected?.pagesBefore : selected?.pagesAfter) ?? []
        return NSMenu(pages.prefix(15).map { page in item(page.url, page.title ?? "") { [weak self] in self?.go(to: page, inNewTab: $0) } }
            + [.separator(), Command.history.item(for: self)])
    }
    func reloadMenu() -> NSMenu {
        let empty = NSMenuItem.action(String(localized: "Empty Cache and Reload")) { [weak self] in
            if let self, let selected { Task { await self.reloadWithoutCopies(selected) } }
        }
        empty.image = .menu("trash")
        return NSMenu([Command.reload.item(for: self), Command.reloadFresh.item(for: self), empty])
    }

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

    /// Those that run. Each can be opened, shown in the toolbar or not, and set up, all from its own line.
    func extensionsMenu() -> NSMenu {
        guard let extensions = profile.extensions else {
            let none = NSMenuItem(title: String(localized: "Private windows don’t use extensions"), action: nil, keyEquivalent: "")
            return NSMenu([none, .separator(), Command.extensions.item(for: self)])
        }
        let items = extensions.known.filter { extensions.running[$0.id] != nil }.map { one in
            let item = NSMenuItem.action(one.name) { [weak self] in extensions.running[one.id]?.performAction(for: self?.selected) }
            item.view = ExtensionRow(one, in: extensions, icon: extensions.icon(one, for: selected)) { [weak self] in self?.showOptions(ofExtension: one.id) }
            return item
        }
        let menu = NSMenu(items + (items.isEmpty ? [] : [.separator()]) + [Command.extensions.item(for: self)])
        menu.delegate = RowLighter.shared
        return menu
    }
    private func showOptions(ofExtension id: String) {
        if let url = profile.extensions?.running[id]?.optionsPageURL { open(URLRequest(url: url), from: selected, select: true) }
    }

    /// For a right click on the button of an extension.
    func menu(forExtension id: String) -> NSMenu {
        guard let extensions = profile.extensions, let one = extensions.known.first(where: { $0.id == id }), let context = extensions.running[id] else { return extensionsMenu() }
        let own = context.action(for: selected)?.menuItems ?? []
        let options = NSMenuItem.action(String(localized: "Options…")) { [weak self] in self?.showOptions(ofExtension: id) }
        let pin = NSMenuItem.action(one.isInToolbar ? String(localized: "Remove from Toolbar") : String(localized: "Show in Toolbar")) { extensions.setInToolbar(id, !one.isInToolbar) }
        let restart = NSMenuItem.action(String(localized: "Restart Extension")) { [weak self] in Task { await extensions.restart(id, in: self?.window) } }
        restart.toolTip = String(localized: "Stops it and starts it again. Its settings stay.")
        let off = NSMenuItem.action(String(localized: "Turn Off")) { extensions.turnOff(id) }
        return NSMenu([.sectionHeader(title: one.name)] + own + (own.isEmpty ? [] : [.separator()])
            + (context.optionsPageURL == nil ? [] : [options]) + [pin, .separator(), restart, off, .separator(), Command.extensions.item(for: self)])
    }

    /// For a right click on an empty place among the tabs.
    func stripMenu() -> NSMenu {
        NSMenu([Command.newTab.item(for: self), Command.reopenTab.item(for: self), Command.bookmarkAll.item(for: self), .separator(),
                Command.sideTabs.item(for: self), Command.settings.item(for: self)])
    }

    /// The menu of a tab, which need not be the one in front.
    func menu(for tab: Tab) -> NSMenu {
        func item(_ title: String, _ symbol: String, isEnabled: Bool = true, _ run: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem.action(title, run)
            (item.image, item.isEnabled) = (.menu(symbol), isEnabled)
            return item
        }
        let hasPage = tab.url != nil, host = tab.url?.host(), place = tabs.firstIndex(of: tab) ?? 0
        // Pinned tabs only close one by one.
        let before = tabs[..<place].filter { !$0.isPinned }, after = tabs[min(place + 1, tabs.count)...].filter { !$0.isPinned }
        let hasMutedSite = tab.hasMutedSite, canMute = Tab.canMute && hasPage
        var items = [
            item(words.new, "plus.square") { [weak self] in self?.openTab(after: tab) },
            item(String(localized: "Move Tab to New Window"), "macwindow", isEnabled: tabs.count > 1) { [weak self] in self?.moveToNewWindow(tab) },
            .separator(),
            item(String(localized: "Copy Link"), "link", isEnabled: hasPage) { [weak self] in self?.copy(tab.url) },
            .separator(),
            item(tab.isPinned ? String(localized: "Unpin Tab") : String(localized: "Pin Tab"), tab.isPinned ? "pin.slash" : "pin") { [weak self] in self?.pin(tab, !tab.isPinned) },
            .separator(),
            // A page that sleeps is loaded when it wakes.
            item(String(localized: "Reload"), "arrow.clockwise", isEnabled: hasPage) { [weak self] in if tab.isAsleep, tab.trouble == nil { self?.prepare(tab) } else { tab.reload() } },
            item(String(localized: "Duplicate"), "plus.square.on.square", isEnabled: hasPage) { [weak self] in self?.duplicate(tab) },
            item(tab.isMuted ? String(localized: "Unmute Tab") : String(localized: "Mute Tab"), tab.isMuted ? "speaker.wave.2" : "speaker.slash", isEnabled: canMute && !hasMutedSite) { [weak self] in
                self?.mute(tab, !tab.isMuted)
            },
            item(hasMutedSite ? String(localized: "Unmute Site") : String(localized: "Mute Site"), hasMutedSite ? "speaker.wave.2" : "speaker.slash", isEnabled: canMute && host != nil) { [weak self] in
                if let host { self?.muteSite(host, !hasMutedSite) }
            },
            .separator(),
            item(String(localized: "Sleep Tab"), "moon", isEnabled: tab.webView != nil && tabs.count > 1) { [weak self] in Task { await self?.sleep([tab]) } },
            item(String(localized: "Sleep Other Tabs"), "moon.stars", isEnabled: tabs.contains { $0 !== tab && $0.webView != nil }) { [weak self] in Task { await self?.sleep(self?.tabs.filter { $0 !== tab } ?? []) } },
            .separator(),
            item(String(localized: "Close Tab"), "xmark") { [weak self] in self?.close(tab) },
            item(String(localized: "Close Other Tabs"), "xmark.square", isEnabled: !before.isEmpty || !after.isEmpty) { [weak self] in self?.close(before + after, keeping: tab) },
            item(words.before, words.arrows.0, isEnabled: !before.isEmpty) { [weak self] in self?.close(before, keeping: tab) },
            item(words.after, words.arrows.1, isEnabled: !after.isEmpty) { [weak self] in self?.close(after, keeping: tab) },
        ]
        if let extensions = profile.extensions {
            let own = extensions.known.compactMap { extensions.running[$0.id] }.flatMap { $0.menuItems(for: tab) }
            if !own.isEmpty { items += [.separator()] + own }
        }
        let menu = NSMenu(items)
        menu.autoenablesItems = false
        return menu
    }
    /// Where the tabs before and after one are: above and below it at the side, and the other way round from right to left.
    private var words: (new: String, before: String, after: String, arrows: (String, String)) {
        let left = String(localized: "Close Tabs to the Left"), right = String(localized: "Close Tabs to the Right")
        if strip.isAtSide { return (String(localized: "New Tab Below"), String(localized: "Close Tabs Above"), String(localized: "Close Tabs Below"), ("arrow.up.to.line", "arrow.down.to.line")) }
        if strip.isMirrored { return (String(localized: "New Tab to the Left"), right, left, ("arrow.right.to.line", "arrow.left.to.line")) }
        return (String(localized: "New Tab to the Right"), left, right, ("arrow.left.to.line", "arrow.right.to.line"))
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

/// Tells lines of our own when they are chosen, which a menu only does for its own.
private final class RowLighter: NSObject, NSMenuDelegate {
    static let shared = RowLighter()
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for one in menu.items { (one.view as? ExtensionRow)?.isLit = one === item }
    }
}

/// `icon  Name      pin  options`. The menu stays open while pinning, and a click beside the buttons opens the extension.
final class ExtensionRow: NSView {
    private let id: String, extensions: Extensions, showOptions: () -> Void
    private let picture = NSImageView(), label: NSTextField
    let pin = IconButton("", ""), options = IconButton("gearshape", String(localized: "Options"))
    var isLit = false { didSet { if isLit != oldValue { show() } } }

    init(_ one: Extensions.Known, in extensions: Extensions, icon: NSImage?, showOptions: @escaping () -> Void) {
        (id, self.extensions, self.showOptions) = (one.id, extensions, showOptions)
        label = NSTextField(labelWithString: one.name)
        super.init(frame: .zero)
        picture.image = icon
        label.font = .menuFont(ofSize: 0)
        label.lineBreakMode = .byTruncatingTail
        (pin.target, pin.action, options.target, options.action) = (self, #selector(turnPin), self, #selector(open))
        options.isEnabled = extensions.running[id]?.optionsPageURL != nil
        for view in [picture, label, pin, options] { addSubview(view) }
        setFrameSize(NSSize(width: max(250, min(380, label.intrinsicContentSize.width + 36 + 80)), height: 30))
        autoresizingMask = .width
        show()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func show() {
        let isPinned = extensions.known.first { $0.id == id }?.isInToolbar == true
        pin.show(isPinned ? "pin.fill" : "pin", isPinned ? String(localized: "Remove from Toolbar") : String(localized: "Show in Toolbar"))
        label.textColor = isLit ? .selectedMenuItemTextColor : .labelColor
        options.contentTintColor = isLit ? .selectedMenuItemTextColor : nil
        pin.contentTintColor = isLit ? .selectedMenuItemTextColor : isPinned ? .controlAccentColor : nil
        needsDisplay = true
    }
    @objc private func turnPin() {
        extensions.setInToolbar(id, extensions.known.first { $0.id == id }?.isInToolbar != true)
        show()
    }
    @objc private func open() { leave { self.showOptions() } }
    /// Once the menu is gone.
    private func leave(_ then: @escaping @MainActor () -> Void) {
        enclosingMenuItem?.menu?.cancelTracking()
        outsideOfTasks(then)
    }
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)), let item = enclosingMenuItem, let action = item.action else { return }
        let target = item.target
        leave { _ = target?.perform(action, with: item) }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard isLit else { return }
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 7, yRadius: 7).fill()
    }
    override func layout() {
        super.layout()
        let h = label.intrinsicContentSize.height, width = bounds.width
        lay(picture, 14, (bounds.height - 16) / 2, 16, 16)
        lay(label, 36, ((bounds.height - h) / 2).rounded(), width - 36 - 76, h)
        lay(pin, width - 70, 2, 26, 26)
        lay(options, width - 40, 2, 26, 26)
    }
}
