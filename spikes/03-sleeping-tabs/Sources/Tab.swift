import AppKit
import WebKit

/// What is kept of a page while its web view is gone.
struct Saved {
    let url: URL
    let title: String
    /// WebKit's own record of the history list, the scroll position and what was typed into forms.
    let session: Any?
    let place: Place
}

/// Where the reader was. WebKit restores the page's own scrolling, but not that of a box inside it, which is
/// how most web apps scroll. The box is found again by its position among its parents' children.
struct Place {
    var x = 0.0, y = 0.0, inner = 0.0
    var path: [Int] = []

    static let twoFrames = "for (let i = 0; i < 2; i++) await new Promise(r => requestAnimationFrame(r))"
    static let find = """
    let e = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
    while (e && !(e.scrollTop > 0 && e !== document.scrollingElement)) e = e.parentElement;
    const path = [], inner = e?.scrollTop ?? 0;
    for (; e?.parentElement; e = e.parentElement) path.unshift([...e.parentElement.children].indexOf(e));
    return { x: scrollX, y: scrollY, inner, path };
    """
    private static let tools = """
    const frame = () => new Promise(r => requestAnimationFrame(r));
    const box = () => path.reduce((e, i) => e?.children[i], document.documentElement);
    const there = () => path.length ? Math.abs((box()?.scrollTop ?? -9) - inner) < 2 : Math.abs(scrollY - y) < 2 && Math.abs(scrollX - x) < 2;
    const go = () => { if (path.length) { const b = box(); if (b) b.scrollTop = inner } else scrollTo({ left: x, top: y, behavior: 'instant' }) };

    """
    /// Many sites load their content late, or scroll to the top themselves once they start. So the old place is
    /// kept until three seconds after loading, or until the reader does something.
    static let hold = tools + """
    let done = false, end = Infinity;
    for (const e of ['wheel', 'pointerdown', 'keydown', 'touchstart']) addEventListener(e, () => done = true, { capture: true, once: true, passive: true });
    while (!done && performance.now() < Math.min(end, 15000)) {
      if (document.readyState === 'complete' && end === Infinity) end = performance.now() + 3000;
      if (document.readyState !== 'loading' && !there()) go();
      await frame();
    }
    """
    /// Done when the page has painted at the old place, or a second after it has loaded without getting there.
    static let restore = tools + """
    let late = 0;
    while (document.readyState === 'loading' || !there()) {
      if (document.readyState === 'complete' && (late ||= performance.now() + 1000) <= performance.now()) break;
      await frame();
    }
    await frame(); await frame();
    """
    var arguments: [String: Any] { ["x": x, "y": y, "inner": inner, "path": path] }
}

/// A tab is new (no page yet), awake, asleep, or waking. While it wakes, its last picture covers the page.
@MainActor final class Tab: NSObject, WKNavigationDelegate, WKUIDelegate {
    unowned let browser: BrowserWindow
    private(set) var webView: WKWebView?
    private(set) var saved: Saved?
    /// How the page last looked, taken when the user left it.
    var picture: Picture?
    /// The web view has painted something worth showing, so the picture can go.
    private(set) var isReady = false
    private(set) var icon: NSImage?
    private var observers: [NSKeyValueObservation] = []
    private var watch: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    var onCommit: (() -> Void)?
    var onReady: (() -> Void)?

    init(browser: BrowserWindow) { self.browser = browser }

    var isAsleep: Bool { saved != nil && webView == nil }
    var url: URL? { saved?.url ?? webView?.url }
    var title: String {
        if let saved { return saved.title }
        guard let webView else { return "New Tab" }
        return webView.title.flatMap { $0.isEmpty ? nil : $0 } ?? webView.url?.host() ?? "Loading…"
    }

    func attach(_ view: WKWebView) {
        webView = view
        view.navigationDelegate = self
        view.uiDelegate = self
        observers = [
            view.observe(\.title) { [weak self] _, _ in self?.changed() },
            view.observe(\.url) { [weak self] _, _ in self?.changed() },
            view.observe(\.canGoBack) { [weak self] _, _ in self?.changed() },
            view.observe(\.canGoForward) { [weak self] _, _ in self?.changed() },
        ]
    }
    private nonisolated func changed() { MainActor.assumeIsolated { browser.tabChanged(self) } }

    func load(_ url: URL) {
        saved = nil
        picture = nil
        isReady = true
        webView?.load(URLRequest(url: url))
    }

    // MARK: Sleep and wake

    /// Gives the page's memory back. The picture must have been taken already.
    func sleep() async {
        guard let view = webView, saved == nil, isReady, let url = view.url else { return }
        let at = try? await view.callAsyncJavaScript(Place.find, contentWorld: .defaultClient) as? [String: Any]
        guard webView === view else { return }
        let place = Place(x: at?["x"] as? Double ?? 0, y: at?["y"] as? Double ?? 0, inner: at?["inner"] as? Double ?? 0, path: at?["path"] as? [Int] ?? [])
        saved = Saved(url: url, title: title, session: view.interactionState, place: place)
        drop()
    }

    private func drop() {
        watch?.cancel()
        deadline?.cancel()
        observers = []
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        isReady = false
        browser.tabChanged(self)
    }

    /// Starts loading the page again. It is not shown until `isReady`.
    func wake() {
        guard let saved, webView == nil else { return }
        attach(browser.takeWebView())
        if let session = saved.session { webView!.interactionState = session }
        if saved.session == nil || webView!.url == nil { webView!.load(URLRequest(url: saved.url)) }
        // Never leave the picture up for good, whatever the page does.
        deadline = Task { try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { finish() } }
    }

    /// Back to sleep when a wake turns out not to be needed.
    func cancelWake() { if saved != nil, webView != nil { drop() } }

    /// The user is trying to use the page, so stop waiting for it to look right.
    func hurry() { if didPaint { finish() } }
    private var didPaint = false

    private func finish() {
        guard saved != nil, webView != nil else { return }
        watch?.cancel()
        deadline?.cancel()
        saved = nil
        isReady = true
        onReady?()
        browser.pageReady(self)
    }

    /// Waits until the page has painted at the old place, then until it looks like its picture.
    private func revealWhenPainted(_ view: WKWebView, _ place: Place) {
        didPaint = false
        watch?.cancel()
        Task { _ = try? await view.callAsyncJavaScript(Place.hold, arguments: place.arguments, contentWorld: .defaultClient) }
        watch = Task {
            _ = try? await view.callAsyncJavaScript(Place.restore, arguments: place.arguments, contentWorld: .defaultClient)
            didPaint = true
            // A page that builds itself with scripts is still empty at this point. Waiting costs little,
            // because a click or a scroll shows the page at once.
            var loaded: ContinuousClock.Instant?, still: ContinuousClock.Instant?
            while !Task.isCancelled, let picture {
                let (matches, unchanged) = await picture.compare(view)
                if matches { break }
                if !view.isLoading { loaded = loaded ?? .now }
                still = unchanged ? still ?? .now : nil
                if let loaded, let still, ContinuousClock.now - max(loaded, still) > .milliseconds(500) { break }
                if let loaded, ContinuousClock.now - loaded > .milliseconds(2500) { break }
                try? await Task.sleep(for: .milliseconds(30))
            }
            if !Task.isCancelled { finish() }
        }
    }

    // MARK: WebKit

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        onCommit?()
        if let saved { revealWhenPainted(webView, saved.place) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url, url.scheme?.hasPrefix("http") == true else { return }
        core.recordVisit(url: url.absoluteString, title: webView.title ?? "")
        Task { await findIcon(webView, url) }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish() }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let view = WKWebView(frame: .zero, configuration: configuration)
        let tab = Tab(browser: browser)
        tab.attach(view)
        tab.isReady = true
        browser.insert(tab, after: self)
        return view
    }

    private static var icons: [String: NSImage] = [:]
    private func findIcon(_ view: WKWebView, _ url: URL) async {
        guard let host = url.host() else { return }
        if Self.icons[host] == nil {
            let script = "return document.querySelector('link[rel~=icon]')?.href ?? new URL('/favicon.ico', location).href"
            guard let link = try? await view.callAsyncJavaScript(script, contentWorld: .defaultClient) as? String, let from = URL(string: link),
                  let (data, reply) = try? await URLSession.shared.data(from: from), (reply as? HTTPURLResponse)?.statusCode == 200,
                  let image = NSImage(data: data) else { return }
            Self.icons[host] = image
        }
        icon = Self.icons[host]
        browser.tabChanged(self)
    }
}
