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
    private let content = NSView()
    private let newTabPage = NewTabPage()
    let dataStore: WKWebsiteDataStore
    /// When the last new tab had the address field ready to type in.
    var newTabReady: ((CFTimeInterval) -> Void)?

    init(dataStore: WKWebsiteDataStore) {
        self.dataStore = dataStore
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 320)
        let root = RootView(strip: strip, bar: Toolbar(browser: self, field: omnibox.field), content: content, list: omnibox.list)
        window.contentView = root
        window.center()
        omnibox.onGo = { [weak self] in self?.go(to: $0) }
        newTab(nil)
    }

    func makeWebView() -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = dataStore
        c.applicationNameForUserAgent = "Version/27.0 Safari/605.1.15"
        return WKWebView(frame: content.bounds, configuration: c)
    }

    // MARK: Tabs

    /// Focus first, draw second: when this returns, the next key press goes to the address field.
    @objc func newTab(_ sender: Any?) {
        let tab = Tab(browser: self)
        tabs.append(tab)
        select(tab)
        newTabReady?(CACurrentMediaTime())
    }

    func insert(_ tab: Tab, after other: Tab) {
        tabs.insert(tab, at: (tabs.firstIndex(of: other) ?? tabs.count - 1) + 1)
        select(tab)
    }

    func select(_ tab: Tab) {
        guard selected !== tab else { return }
        selected = tab
        omnibox.dismiss()
        showContent()
        strip.reload()
    }

    private func showContent() {
        guard let selected else { return }
        let view: NSView = selected.webView ?? newTabPage
        if view.superview !== content {
            view.frame = content.bounds
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }
        content.subviews.filter { $0 !== view }.forEach { $0.removeFromSuperview() }
        omnibox.field.stringValue = selected.webView?.url?.absoluteString ?? ""
        window.makeFirstResponder(selected.webView ?? omnibox.field)
    }

    func close(_ tab: Tab) {
        guard let i = tabs.firstIndex(of: tab) else { return }
        if let url = tab.webView?.url { closed.append(url) }
        tabs.remove(at: i)
        tab.webView?.removeFromSuperview()
        guard !tabs.isEmpty else { return window.close() }
        if selected === tab { selected = nil; select(tabs[min(i, tabs.count - 1)]) } else { strip.reload() }
    }

    func tabChanged(_ tab: Tab) {
        strip.reload()
        if tab === selected, omnibox.field.currentEditor() == nil { omnibox.field.stringValue = tab.webView?.url?.absoluteString ?? "" }
    }

    func go(to url: URL) {
        guard let selected else { return }
        if selected.webView == nil { selected.attach(makeWebView()) }
        showContent()
        omnibox.field.stringValue = url.absoluteString
        selected.webView?.load(URLRequest(url: url))
        strip.reload()
    }

    // MARK: Menu actions

    @objc func closeTab(_ sender: Any?) { if let selected { close(selected) } }
    @objc func reopenTab(_ sender: Any?) { if let url = closed.popLast() { newTab(nil); go(to: url) } }
    @objc func openLocation(_ sender: Any?) { window.makeFirstResponder(omnibox.field); omnibox.field.selectText(nil) }
    @objc func reloadPage(_ sender: Any?) { selected?.webView?.reload() }
    @objc func goBack(_ sender: Any?) { selected?.webView?.goBack() }
    @objc func goForward(_ sender: Any?) { selected?.webView?.goForward() }
    @objc func nextTab(_ sender: Any?) { step(1) }
    @objc func previousTab(_ sender: Any?) { step(-1) }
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
        for view in [strip, bar, content, list] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        strip.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 40)
        bar.frame = NSRect(x: 0, y: 40, width: bounds.width, height: 44)
        content.frame = NSRect(x: 0, y: 84, width: bounds.width, height: bounds.height - 84)
        list.setFrameOrigin(NSPoint(x: 116, y: 82))
        list.setFrameSize(NSSize(width: bounds.width - 132, height: list.frame.height))
    }
}

@MainActor final class Toolbar: NSView {
    private let field: NSTextField
    private let pill = NSView()
    private var buttons: [NSButton] = []
    init(browser: BrowserWindow, field: NSTextField) {
        self.field = field
        super.init(frame: .zero)
        wantsLayer = true
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 15
        for (symbol, name, action) in [("chevron.left", "Back", #selector(BrowserWindow.goBack(_:))),
                                       ("chevron.right", "Forward", #selector(BrowserWindow.goForward(_:))),
                                       ("arrow.clockwise", "Reload", #selector(BrowserWindow.reloadPage(_:)))] {
            let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: name)!, target: browser, action: action)
            b.isBordered = false
            buttons.append(b)
            addSubview(b)
        }
        addSubview(pill)
        pill.addSubview(field)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        pill.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }
    override func layout() {
        super.layout()
        for (i, b) in buttons.enumerated() { b.frame = NSRect(x: 10 + CGFloat(i) * 34, y: 8, width: 28, height: 28) }
        pill.frame = NSRect(x: 116, y: 7, width: bounds.width - 132, height: 30)
        let h = field.intrinsicContentSize.height
        field.frame = NSRect(x: 14, y: ((30 - h) / 2).rounded(), width: pill.bounds.width - 28, height: h)
    }
}

@MainActor final class NewTabPage: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor }
    init() { super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
}
