import WebKit

/// A web view with the browser's own context menu. WebKit makes the menu and knows what was clicked; this changes the
/// items that mean something else in a browser with tabs, and adds the browser's own to a click on the page itself.
final class PageView: WKWebView {
    /// With this, WebKit ends the scrollbars where the page's corners begin to curve.
    @available(macOS 27, *) override var cornerConfiguration: NSViewCornerConfiguration? { .corners(radius: .containerConcentric(Look.corner)) }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        arrange(menu)
        #if DEBUG
        if Session.isCheck {
            let items = menu.items
            menu.removeAllItems()
            let copy = NSMenu(items)
            (copy.allowsContextMenuPlugIns, copy.automaticallyInsertsWritingToolsItems) = (menu.allowsContextMenuPlugIns, menu.automaticallyInsertsWritingToolsItems)
            Self.caught = copy
            // Even an empty menu waits for a click.
            for delay in [0, 0.05, 0.2] {
                menu.perform(#selector(NSMenu.cancelTrackingWithoutAnimation), with: nil, afterDelay: delay, inModes: [.common, .eventTracking])
            }
        }
        #endif
    }
    #if DEBUG
    /// The last menu, for the checks.
    static var caught: NSMenu?
    #endif

    func arrange(_ menu: NSMenu) {
        guard let tab = navigationDelegate as? Tab, let browser = tab.owner else { return }
        // Among the services is a search in Safari. All of them are still in the app's own menu.
        menu.leaveOutSystemItems()
        func find(_ name: String) -> NSMenuItem? { menu.items.first { $0.identifier?.rawValue == "WKMenuItemIdentifier" + name } }
        func put(_ items: [NSMenuItem], for old: NSMenuItem) {
            let at = menu.index(of: old)
            menu.removeItem(at: at)
            for (i, item) in items.enumerated() { menu.insertItem(item, at: at + i) }
        }

        // The page itself. Words, links and pictures have enough items of their own.
        if let reload = find("Reload") {
            for name in ["GoBack", "GoForward", "Stop"] { find(name).map(menu.removeItem) }
            put(browser.pageMenu(), for: reload)
            menu.insertItem(Command.source.item(for: browser), at: find("InspectElement").map(menu.index) ?? menu.items.count)
        }
        for item in [.separator(), browser.restItem] { menu.addItem(item) }
        if let open = find("OpenLinkInNewWindow"), let link = tab.pointed.link {
            find("OpenLink").map(menu.removeItem)
            put([.action(String(localized: "Open Link in New Tab")) { browser.open(URLRequest(url: link), from: tab, select: false) },
                 .action(String(localized: "Open Link in New Window")) { browser.session.newWindow(isPrivate: browser.profile.id == nil).go(to: link) },
                 .action(String(localized: "Open Link in Private Window")) { browser.session.newWindow(isPrivate: true).go(to: link) }], for: open)
        }
        if let open = find("OpenImageInNewWindow"), let image = tab.pointed.image {
            put([.action(String(localized: "Open Image in New Tab")) { browser.open(URLRequest(url: image), from: tab, select: false) }], for: open)
        }
        // WebKit starts these downloads itself, but only tells an app about them that uses its private interface.
        for (name, url) in [("DownloadLinkedFile", tab.pointed.link), ("DownloadImage", tab.pointed.image)] {
            if let item = find(name), let url { put([.action(item.title) { browser.download(url) }], for: item) }
        }
        if let search = find("SearchWeb"), let words = selection, let url = URL(string: browser.profile.core.searchUrl(text: words)) {
            let short = words.count > 24 ? words.prefix(23) + "…" : words
            put([.action(String(localized: "Search \(Settings.engine) for “\(short)”")) { browser.open(URLRequest(url: url), from: tab, select: true) }], for: search)
        }
        for (item, next) in zip(menu.items, Array(menu.items.dropFirst()) + [.separator()]) where item.isSeparatorItem && next.isSeparatorItem { menu.removeItem(item) }
    }

    /// The selected text, also in a frame. WebKit writes it to any clipboard, so a private one will do.
    private var selection: String? {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        // Part of AppKit's services, which Swift does not know about for web views.
        let write = NSSelectorFromString("writeSelectionToPasteboard:types:")
        guard responds(to: write) else { return nil }
        // WebKit only answers to the old name of this type.
        let text = NSPasteboard.PasteboardType("NSStringPboardType")
        perform(write, with: board, with: [text])
        let words = board.string(forType: text)?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words?.isEmpty == false ? words : nil
    }
}

extension WKWebView {
    /// Lets go of the page for good. A hidden page may never answer what it was asked, such as to wait until it has
    /// painted, and whoever waits for the answer, or for the page to load, keeps it in memory. This answers everything.
    func end() {
        if responds(to: Selector(("_close"))) { perform(Selector(("_close"))) }
    }
}
