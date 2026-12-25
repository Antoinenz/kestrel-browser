import AppKit
import WebKit

/// A tab without a web view is a new tab: the page is native, so there is nothing to load.
@MainActor final class Tab: NSObject, WKNavigationDelegate, WKUIDelegate {
    unowned let browser: BrowserWindow
    private(set) var webView: WKWebView?
    private var observers: [NSKeyValueObservation] = []
    var onCommit: (() -> Void)?

    init(browser: BrowserWindow) { self.browser = browser }

    var title: String {
        guard let webView else { return "New Tab" }
        return webView.title.flatMap { $0.isEmpty ? nil : $0 } ?? webView.url?.host() ?? "Loading…"
    }

    func attach(_ view: WKWebView) {
        webView = view
        view.navigationDelegate = self
        view.uiDelegate = self
        view.isInspectable = true
        view.allowsBackForwardNavigationGestures = true
        observers = [
            view.observe(\.title) { [weak self] _, _ in self?.changed() },
            view.observe(\.url) { [weak self] _, _ in self?.changed() },
        ]
    }

    private nonisolated func changed() { MainActor.assumeIsolated { browser.tabChanged(self) } }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { onCommit?() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url, url.scheme?.hasPrefix("http") == true {
            core.recordVisit(url: url.absoluteString, title: webView.title ?? "")
        }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let view = WKWebView(frame: .zero, configuration: configuration)
        let tab = Tab(browser: browser)
        tab.attach(view)
        browser.insert(tab, after: self)
        return view
    }
}

/// The horizontal strip. Laid out by hand and never animated, so a new tab is there on the next frame.
@MainActor final class TabStrip: NSView {
    unowned let browser: BrowserWindow
    private var items: [TabItem] = []
    private let plus = NSButton()
    private let leading: CGFloat = 84 // room for the window buttons
    /// Set after closing a tab with the mouse: widths stay put until the pointer leaves, so the next
    /// close button lands under it.
    private var frozenWidth: CGFloat?

    init(browser: BrowserWindow) {
        self.browser = browser
        super.init(frame: .zero)
        wantsLayer = true
        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")
        plus.isBordered = false
        plus.target = browser
        plus.action = #selector(BrowserWindow.newTab(_:))
        addSubview(plus)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }

    func reload() {
        while items.count < browser.tabs.count { let i = TabItem(strip: self); items.append(i); addSubview(i) }
        while items.count > browser.tabs.count { items.removeLast().removeFromSuperview() }
        for (item, tab) in zip(items, browser.tabs) { item.show(tab, selected: tab === browser.selected) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard !items.isEmpty else { return }
        let room = bounds.width - leading - 40
        let width = min(frozenWidth ?? 220, 220, room / CGFloat(items.count)).rounded(.down)
        for (i, item) in items.enumerated() {
            item.frame = NSRect(x: leading + CGFloat(i) * width, y: 6, width: width - 2, height: bounds.height - 6)
        }
        plus.frame = NSRect(x: leading + CGFloat(items.count) * width + 4, y: 8, width: 26, height: 26)
    }

    func close(_ item: TabItem) {
        guard let tab = item.tab else { return }
        frozenWidth = item.frame.width + 2
        browser.close(tab)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseExited(with event: NSEvent) { frozenWidth = nil; needsLayout = true }
}

@MainActor final class TabItem: NSView {
    private unowned let strip: TabStrip
    private(set) weak var tab: Tab?
    private let label = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private var selected = false
    private var hovered = false

    init(strip: TabStrip) {
        self.strip = strip
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: 12)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        closeButton.isBordered = false
        closeButton.target = self
        closeButton.action = #selector(closeTab)
        addSubview(label)
        addSubview(closeButton)
        setAccessibilityRole(.radioButton)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ tab: Tab, selected: Bool) {
        self.tab = tab
        self.selected = selected
        if label.stringValue != tab.title { label.stringValue = tab.title }
        toolTip = tab.title
        setAccessibilityLabel(tab.title)
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let color: NSColor = selected ? .controlBackgroundColor : hovered ? .quaternaryLabelColor : .clear
        layer?.backgroundColor = color.cgColor
        label.textColor = selected ? .labelColor : .secondaryLabelColor
        closeButton.isHidden = !(selected || hovered) || bounds.width < 44
    }

    override func layout() {
        super.layout()
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 12, y: ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - 40), height: h)
        closeButton.frame = NSRect(x: bounds.width - 24, y: ((bounds.height - 18) / 2).rounded(), width: 18, height: 18)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { if let tab { strip.browser.select(tab) } }
    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { closeTab() } }
    @objc private func closeTab() { strip.close(self) }
}
