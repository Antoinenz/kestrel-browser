import AppKit
import WebKit

/// What WebKit does with a page nobody can see. The default pauses it completely after a while.
@MainActor var inactivePolicy = WKPreferences.InactiveSchedulingPolicy.suspend
let safariUserAgentSuffix = "Version/27.0 Safari/605.1.15"

func log(_ message: String) {
    let t = String(format: "%8.3f", Date().timeIntervalSince(launchTime))
    print("[\(t)] \(message)")
    fflush(stdout)
}
let launchTime = Date()

/// One tab. The extension system sees it through `WKWebExtensionTab`.
@MainActor final class SpikeTab: NSObject, WKWebExtensionTab, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    unowned let browser: Browser
    private var observers: [NSKeyValueObservation] = []
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []

    init(browser: Browser, configuration: WKWebViewConfiguration) {
        self.browser = browser
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isInspectable = true
        observers = [
            webView.observe(\.title) { [weak self] _, _ in self?.changed(.title) },
            webView.observe(\.url) { [weak self] _, _ in self?.changed(.URL) },
            webView.observe(\.isLoading) { [weak self] _, _ in self?.changed(.loading) },
        ]
    }

    private nonisolated func changed(_ properties: WKWebExtension.TabChangedProperties) {
        MainActor.assumeIsolated {
            browser.controller.didChangeTabProperties(properties, for: self)
            browser.refreshUI()
        }
    }

    func load(_ url: URL) async {
        await withCheckedContinuation { loadWaiters.append($0); webView.load(URLRequest(url: url)) }
    }
    private func finishLoad() { let w = loadWaiters; loadWaiters = []; w.forEach { $0.resume() } }

    // WKWebExtensionTab
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { browser }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { browser.tabs.firstIndex(of: self) ?? NSNotFound }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func isSelected(for context: WKWebExtensionContext) -> Bool { browser.activeTab === self }
    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        browser.select(self); completionHandler(nil)
    }
    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        browser.close(self); completionHandler(nil)
    }

    // Navigation
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        log("tab finished: \(redacted(webView.url))"); finishLoad()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        log("tab failed: \(error.localizedDescription)"); finishLoad()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        log("tab failed early: \(error.localizedDescription)"); finishLoad()
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { log("web process terminated") }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        browser.addTab(configuration: configuration).webView
    }
}

/// Login URLs carry secrets in the query and fragment, so logs keep only the host and path.
func redacted(_ url: URL?) -> String {
    guard let url, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "-" }
    c.query = nil; c.fragment = nil
    return c.string ?? "-"
}

/// One window with tabs, an address field and extension buttons.
@MainActor final class Browser: NSObject, WKWebExtensionWindow, NSTextFieldDelegate {
    let controller: WKWebExtensionController
    let window: NSWindow
    private(set) var tabs: [SpikeTab] = []
    private(set) var activeTab: SpikeTab?
    private let address = NSTextField()
    private let picker = NSPopUpButton()
    private let buttons = NSStackView()
    private let content = NSView()
    var contexts: [WKWebExtensionContext] = []

    init(controller: WKWebExtensionController) {
        self.controller = controller
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 810),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Kestrel Spike 1"
        window.isReleasedWhenClosed = false
        address.placeholderString = "Address"
        address.target = self; address.action = #selector(go)
        picker.target = self; picker.action = #selector(pick)
        picker.widthAnchor.constraint(equalToConstant: 220).isActive = true
        let bar = NSStackView(views: [
            NSButton(title: "‹", target: self, action: #selector(back)),
            NSButton(title: "Reload", target: self, action: #selector(reload)),
            NSButton(title: "+", target: self, action: #selector(newTab)), picker, address, buttons,
        ])
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let root = NSStackView(views: [bar, content])
        root.orientation = .vertical; root.spacing = 0
        content.setContentHuggingPriority(.defaultLow, for: .vertical)
        window.contentView = root
        bar.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        content.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    /// For automated runs: keeps a thin strip on screen, because WebKit pauses pages in windows that are fully covered.
    func showSliver(hidden: Bool) {
        window.layoutIfNeeded()
        if hidden { return window.orderBack(nil) }
        let screen = NSScreen.main?.visibleFrame ?? .zero
        window.level = .floating
        window.setFrameOrigin(NSPoint(x: screen.maxX - 24, y: screen.minY))
        window.orderFrontRegardless()
    }

    func configuration() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.webExtensionController = controller
        c.applicationNameForUserAgent = safariUserAgentSuffix
        c.preferences.inactiveSchedulingPolicy = inactivePolicy
        return c
    }

    @discardableResult func addTab(configuration: WKWebViewConfiguration? = nil, select: Bool = true) -> SpikeTab {
        let tab = SpikeTab(browser: self, configuration: configuration ?? self.configuration())
        tabs.append(tab)
        controller.didOpenTab(tab)
        if select || activeTab == nil { self.select(tab) }
        return tab
    }

    /// Extension pages only load in a web view made from their own context's configuration.
    @discardableResult func open(_ url: URL, select: Bool = true) -> SpikeTab {
        let own = controller.extensionContext(for: url)?.webViewConfiguration
        let tab = addTab(configuration: own, select: select)
        tab.webView.load(URLRequest(url: url))
        return tab
    }

    func select(_ tab: SpikeTab) {
        let previous = activeTab
        guard previous !== tab else { return }
        activeTab = tab
        content.subviews.forEach { $0.removeFromSuperview() }
        tab.webView.frame = content.bounds
        tab.webView.autoresizingMask = [.width, .height]
        content.addSubview(tab.webView)
        controller.didActivateTab(tab, previousActiveTab: previous)
        controller.didSelectTabs([tab])
        if let previous { controller.didDeselectTabs([previous]) }
        refreshUI()
    }

    func close(_ tab: SpikeTab) {
        guard let i = tabs.firstIndex(of: tab) else { return }
        tabs.remove(at: i)
        tab.webView.removeFromSuperview()
        controller.didCloseTab(tab, windowIsClosing: false)
        if activeTab === tab { activeTab = nil; if let next = tabs.last { select(next) } else { newTab() } }
        refreshUI()
    }

    func refreshUI() {
        if address.currentEditor() == nil { address.stringValue = activeTab?.webView.url?.absoluteString ?? "" }
        picker.removeAllItems()
        for (i, tab) in tabs.enumerated() {
            let title = tab.webView.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Tab"
            picker.addItem(withTitle: "\(i + 1). \(title)")
        }
        if let activeTab, let i = tabs.firstIndex(of: activeTab) { picker.selectItem(at: i) }
    }

    /// Updates the buttons in place. An open popup is attached to its button, so replacing the button closes the popup,
    /// and Proton Pass updates its button every time the popup opens.
    func refreshButtons() {
        while buttons.arrangedSubviews.count < contexts.count {
            let b = NSButton(title: "", target: self, action: #selector(runAction(_:)))
            b.tag = buttons.arrangedSubviews.count
            buttons.addArrangedSubview(b)
        }
        for (context, view) in zip(contexts, buttons.arrangedSubviews) {
            guard let b = view as? NSButton else { continue }
            let action = context.action(for: activeTab)
            b.title = action?.badgeText ?? ""
            b.image = action?.icon(for: CGSize(width: 18, height: 18))
            b.imagePosition = b.title.isEmpty ? .imageOnly : .imageLeading
            b.toolTip = context.webExtension.displayName
        }
    }

    func button(for context: WKWebExtensionContext) -> NSView {
        contexts.firstIndex(of: context).flatMap { i in buttons.arrangedSubviews.first { ($0 as? NSButton)?.tag == i } } ?? address
    }

    @objc private func runAction(_ sender: NSButton) { contexts[sender.tag].performAction(for: activeTab) }
    @objc private func back() { activeTab?.webView.goBack() }
    @objc private func reload() { activeTab?.webView.reload() }
    @objc private func newTab() { addTab() }
    @objc private func pick() { if tabs.indices.contains(picker.indexOfSelectedItem) { select(tabs[picker.indexOfSelectedItem]) } }
    @objc private func go() {
        let text = address.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let url = URL(string: text.contains("://") ? text : "https://" + text) else { return }
        window.makeFirstResponder(activeTab?.webView)
        if controller.extensionContext(for: url) != nil { open(url) } else { activeTab?.webView.load(URLRequest(url: url)) }
    }

    // WKWebExtensionWindow
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { activeTab }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    func frame(for context: WKWebExtensionContext) -> CGRect { window.frame }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { window.screen?.frame ?? .zero }
    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        window.makeKeyAndOrderFront(nil); completionHandler(nil)
    }
}
