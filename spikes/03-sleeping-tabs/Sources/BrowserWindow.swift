import AppKit
import WebKit

@MainActor let core = Core()

@MainActor final class BrowserWindow: NSObject {
    let window: NSWindow
    let omnibox = Omnibox()
    private(set) var tabs: [Tab] = []
    private(set) var selected: Tab?
    private var closed: [URL] = []
    private lazy var strip = TabStrip(browser: self)
    private lazy var bar = Toolbar(browser: self, field: omnibox.field, site: omnibox.site)
    let area = PageArea()
    private let newTabPage = NewTabPage()
    private lazy var brokenPage = BrokenPage { [weak self] in self?.reloadPage(nil) }
    let dataStore: WKWebsiteDataStore
    /// A web view with a blank page loaded, so its process is already running.
    private var spare: WKWebView?
    var keepsSpare = true
    var startsSilent = true
    /// How long the last switch took to hand its picture to the screen, in milliseconds.
    private(set) var pictureCost = 0.0
    var mark: ((String) -> Void)?
    var configure: ((WKWebView) -> Void)?

    init(dataStore: WKWebsiteDataStore) {
        self.dataStore = dataStore
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 820),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 320)
        window.contentView = RootView(strip: strip, bar: bar, content: area, list: omnibox.list)
        window.center()
        omnibox.onGo = { [weak self] in self?.go(to: $0) }
        area.onTouch = { [weak self] in
            guard let self, let selected else { return }
            if selected.isReady { area.uncover() } else { selected.hurry() }
        }
        newTab(nil)
        refillSpare(after: 0.5)
    }

    // MARK: Web views

    func makeWebView() -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = dataStore
        c.preferences.isElementFullscreenEnabled = true
        // Like Safari. It also keeps a tab silent that wakes because the pointer rests on it.
        c.mediaTypesRequiringUserActionForPlayback = startsSilent ? .audio : []
        c.applicationNameForUserAgent = "Version/27.0 Safari/605.1.15"
        c.userContentController.addUserScript(WKUserScript(source: Place.watchTyping, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        c.userContentController.add(TypingWatcher(browser: self), contentWorld: .defaultClient, name: "typed")
        let view = WKWebView(frame: area.bounds, configuration: c)
        view.isInspectable = true
        view.allowsBackForwardNavigationGestures = true
        configure?(view)
        return view
    }

    func takeWebView() -> WKWebView {
        defer { if keepsSpare { refillSpare(after: 0.3) } }
        // While its blank page is still loading, that page can win over the one that is asked for.
        if keepsSpare, let view = spare, !view.isLoading { spare = nil; view.frame = area.bounds; return view }
        return makeWebView()
    }

    private func refillSpare(after delay: Double) {
        Task {
            try? await Task.sleep(for: .seconds(delay))
            if keepsSpare, spare == nil { makeSpare() }
        }
    }

    func makeSpare() {
        spare = makeWebView()
        spare!.loadHTMLString("", baseURL: nil)
    }

    // MARK: Tabs

    /// Focus first, draw second: when this returns, the next key press goes to the address field.
    @objc func newTab(_ sender: Any?) {
        let tab = Tab(browser: self)
        tabs.append(tab)
        select(tab)
    }

    func insert(_ tab: Tab, after other: Tab) {
        tabs.insert(tab, at: (tabs.firstIndex(of: other) ?? tabs.count - 1) + 1)
        select(tab)
    }

    func select(_ tab: Tab) {
        guard selected !== tab else { return }
        let old = selected
        selected = tab
        omnibox.dismiss()
        if let picture = tab.picture, tab.url != nil {
            // The picture goes out first. Making a web view takes several frames, and WebKit holds back
            // the window's drawing while a page returns to it.
            let start = CACurrentMediaTime()
            area.show(nil, cover: picture)
            strip.reload()
            CATransaction.flush()
            pictureCost = (CACurrentMediaTime() - start) * 1000
        }
        tab.wake()
        mark?("1 start")
        showSelected()
        mark?("5 shown")
        if let old { leave(old) }
        mark?("6 old page left")
        strip.reload()
        mark?("7 strip")
    }

    private func showSelected() {
        guard let selected else { return }
        area.show(selected.webView ?? (selected.isBroken ? brokenPage : newTabPage), cover: selected.webView == nil ? nil : selected.picture)
        if selected.webView != nil || selected.isBroken { newTabPage.removeFromSuperview() }
        if !selected.isBroken { brokenPage.removeFromSuperview() }
        if selected.isReady { uncoverWhenPainted(selected) }
        mark?("2 page area")
        omnibox.field.address = selected.url?.absoluteString ?? ""
        bar.update(for: selected)
        mark?("3 toolbar")
        window.makeFirstResponder(selected.webView ?? omnibox.field)
        mark?("4 focus")
    }

    /// Even a page that never slept can need a frame or two to paint when it comes back to the window.
    private func uncoverWhenPainted(_ tab: Tab) {
        guard tab.picture != nil, let view = tab.webView else { return }
        let done = { [weak self] in if let self, tab === selected, tab.isReady { area.uncover() } }
        Task { _ = try? await view.callAsyncJavaScript(Place.twoFrames, contentWorld: .defaultClient); done() }
        Task { try? await Task.sleep(for: .seconds(1)); done() }
    }

    /// The old page stays underneath until its picture is taken.
    private func leave(_ tab: Tab) {
        guard let view = tab.webView, tabs.contains(tab) else { return }
        leaving[tab.id] = Task {
            defer { leaving[tab.id] = nil; packOldPictures() }
            await tab.note()
            if tab.isReady, let image = await Picture.take(of: view), let picture = await Picture.prepare(image) { tab.picture = picture }
            if tab !== selected { view.removeFromSuperview() }
        }
    }

    private var leaving: [UInt64: Task<Void, Never>] = [:]

    /// The last three tabs keep a picture that can be shown at once.
    private func packOldPictures() {
        for tab in tabs.sorted(by: { $0.lastSeen > $1.lastSeen }).dropFirst(3) where tab !== selected {
            if let picture = tab.picture, !picture.isPacked { Task { await picture.pack() } }
        }
    }

    /// The process of the page in front died. Loads it once more, or says so if that has just been tried.
    func selectedPageDied(_ tab: Tab) {
        tab.picture = nil
        tab.wake()
        showSelected()
        strip.reload()
    }

    func dropSpare() { spare = nil }

    /// The pointer rests on this tab, so a switch is likely. Wakes it behind the current page.
    func prepare(_ tab: Tab) {
        if let picture = tab.picture { Task { await picture.unpack() } }
        guard tab.isAsleep, !tab.isBroken, tab !== selected else { return }
        for other in tabs where other !== tab && other !== selected && !other.isReady { other.cancelWake() }
        tab.wake()
        area.hideBehind(tab.webView!)
        strip.reload()
    }

    func pageReady(_ tab: Tab) {
        if tab === selected { area.uncover() } else { tab.webView?.removeFromSuperview() }
        strip.reload()
    }

    func sleep(_ list: [Tab]) { Task { await sleep(list) } }

    func sleep(_ list: [Tab]) async {
        for tab in list where tab.webView != nil {
            if tab === selected, let next = tabs.first(where: { $0 !== tab }) { select(next) }
            guard tab !== selected else { continue }
            await leaving[tab.id]?.value
            guard tab.webView != nil, tab !== selected else { continue }
            if tab.picture == nil, let image = await Picture.take(of: tab.webView!) { tab.picture = await Picture.prepare(image) }
            tab.sleep()
        }
    }

    func close(_ tab: Tab) {
        guard let i = tabs.firstIndex(of: tab) else { return }
        if let url = tab.url { closed.append(url) }
        tabs.remove(at: i)
        guard !tabs.isEmpty else { return window.close() }
        if selected === tab { selected = nil; select(tabs[min(i, tabs.count - 1)]) } else { strip.reload() }
        tab.webView?.removeFromSuperview()
    }

    func tabChanged(_ tab: Tab) {
        strip.reload()
        if tab === selected { omnibox.field.address = tab.url?.absoluteString ?? ""; bar.update(for: tab) }
    }

    func go(to url: URL) {
        guard let selected else { return }
        if selected.webView == nil { selected.attach(takeWebView()) }
        selected.load(url)
        showSelected()
        omnibox.field.address = url.absoluteString
        strip.reload()
    }

    // MARK: Menu actions

    @objc func closeTab(_ sender: Any?) { if let selected { close(selected) } }
    @objc func reopenTab(_ sender: Any?) { if let url = closed.popLast() { newTab(nil); go(to: url) } }
    @objc func openLocation(_ sender: Any?) { window.makeFirstResponder(omnibox.field) }
    @objc func reloadPage(_ sender: Any?) {
        guard let selected else { return }
        if selected.isBroken { selected.retry(); showSelected(); strip.reload() } else { selected.webView?.reload() }
    }
    @objc func goBack(_ sender: Any?) { selected?.webView?.goBack() }
    @objc func goForward(_ sender: Any?) { selected?.webView?.goForward() }
    @objc func nextTab(_ sender: Any?) { step(1) }
    @objc func previousTab(_ sender: Any?) { step(-1) }
    @objc func sleepTab(_ sender: Any?) { if let selected { sleep([selected]) } }
    @objc func sleepOthers(_ sender: Any?) { sleep(tabs.filter { $0 !== selected }) }
    @objc func selectNumber(_ sender: NSMenuItem) {
        if sender.tag == 9, let last = tabs.last { select(last) } else if tabs.indices.contains(sender.tag - 1) { select(tabs[sender.tag - 1]) }
    }
    private func step(_ n: Int) {
        guard let selected, let i = tabs.firstIndex(of: selected) else { return }
        select(tabs[(i + n + tabs.count) % tabs.count])
    }
}

@MainActor final class RootView: NSView {
    private let strip: NSView, bar: NSView, content: NSView, list: NSView
    init(strip: NSView, bar: NSView, content: NSView, list: NSView) {
        (self.strip, self.bar, self.content, self.list) = (strip, bar, content, list)
        super.init(frame: .zero)
        wantsLayer = true
        for view in [content, bar, strip, list] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.window.cgColor }
    override func layout() {
        super.layout()
        let (row, gap, width) = (Look.row, Look.gap, bounds.width - Look.gap * 2)
        strip.frame = NSRect(x: gap, y: gap, width: width, height: row)
        bar.frame = NSRect(x: gap, y: gap + row + gap, width: width, height: row)
        content.frame = NSRect(x: gap, y: Look.header, width: width, height: bounds.height - Look.header - gap)
        list.setFrameOrigin(NSPoint(x: gap + Toolbar.fieldStart, y: Look.header - 1))
        list.setFrameSize(NSSize(width: width - Toolbar.fieldStart, height: list.frame.height))
        // Centre the window buttons on the tab row.
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window?.standardWindowButton(kind), let bar = button.superview else { continue }
            button.setFrameOrigin(NSPoint(x: button.frame.minX, y: bar.bounds.height - gap - row / 2 - button.frame.height / 2))
        }
    }
}

@MainActor final class Toolbar: NSView {
    static let fieldStart = (Look.row + 2) * 3 + 4
    private let field: NSTextField
    private let site: SiteLabel
    private let box = NSView()
    private var buttons: [NSButton] = []
    init(browser: BrowserWindow, field: NSTextField, site: SiteLabel) {
        self.field = field
        self.site = site
        super.init(frame: .zero)
        box.wantsLayer = true
        box.layer?.cornerRadius = Look.corner
        for (symbol, name, action) in [("arrow.left", "Back", #selector(BrowserWindow.goBack(_:))),
                                       ("arrow.right", "Forward", #selector(BrowserWindow.goForward(_:))),
                                       ("arrow.clockwise", "Reload", #selector(BrowserWindow.reloadPage(_:)))] {
            let b = IconButton(symbol, name)
            b.target = browser
            b.action = action
            buttons.append(b)
            addSubview(b)
        }
        addSubview(box)
        box.addSubview(field)
        box.addSubview(site)
        site.onChange = { [weak self] in self?.needsLayout = true }
    }
    required init?(coder: NSCoder) { fatalError() }
    func update(for tab: Tab) {
        for (button, on) in zip(buttons, [tab.webView?.canGoBack, tab.webView?.canGoForward, tab.webView.map { _ in true }]) { button.isEnabled = on ?? false }
    }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { box.layer?.backgroundColor = Look.fill.cgColor }
    override func layout() {
        super.layout()
        for (i, b) in buttons.enumerated() { b.frame = NSRect(x: CGFloat(i) * (Look.row + 2), y: 0, width: Look.row, height: Look.row) }
        box.frame = NSRect(x: Self.fieldStart, y: 0, width: bounds.width - Self.fieldStart, height: Look.row)
        let h = field.intrinsicContentSize.height
        site.frame = NSRect(x: 12, y: 0, width: site.width, height: Look.row)
        field.frame = NSRect(x: 10 + site.width, y: ((Look.row - h) / 2).rounded(), width: box.bounds.width - 20 - site.width, height: h)
    }
}

@MainActor final class TypingWatcher: NSObject, WKScriptMessageHandler {
    private weak var browser: BrowserWindow?
    init(browser: BrowserWindow) { self.browser = browser }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        browser?.tabs.first { $0.webView === message.webView }?.typedInFrame = true
    }
}

@MainActor final class BrokenPage: NSView {
    private let retry: () -> Void
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.window.cgColor }
    init(retry: @escaping () -> Void) {
        self.retry = retry
        super.init(frame: .zero)
        wantsLayer = true
        let title = NSTextField(labelWithString: "This page stopped working")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        let button = NSButton(title: "Load It Again", target: self, action: #selector(again))
        let stack = NSStackView(views: [title, button])
        stack.orientation = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func again() { retry() }
}

@MainActor final class NewTabPage: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.window.cgColor }
    init() { super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
}
