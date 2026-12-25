import AppKit
import WebKit

/// What is kept of a page while its web view is gone.
struct Saved {
    let url: URL
    let title: String
    /// WebKit's own record of the history list, the scroll position and what was typed into forms.
    let session: Any?
    /// Unknown when the page's process died before anyone asked.
    let place: Place?
}

/// Where the reader was. WebKit restores the page's own scrolling, but not that of a box inside it, which is
/// how most web apps scroll. The box is found again by its position among its parents' children.
struct Place {
    var x = 0.0, y = 0.0, inner = 0.0
    /// Seconds into a video or recording that was paused partway.
    var media = 0.0
    var path: [Int] = []

    static let twoFrames = "for (let i = 0; i < 2; i++) await new Promise(r => requestAnimationFrame(r))"
    static let find = """
    let e = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
    while (e && !(e.scrollTop > 0 && e !== document.scrollingElement)) e = e.parentElement;
    const path = [], inner = e?.scrollTop ?? 0;
    for (; e?.parentElement; e = e.parentElement) path.unshift([...e.parentElement.children].indexOf(e));
    const typed = (globalThis.typed ?? []).some(r => { const f = r.deref(); return f?.isConnected && (f.value ?? f.textContent ?? '').trim() });
    const media = [...document.querySelectorAll('video,audio')].find(m => m.paused && !m.ended && m.currentTime > 5 && isFinite(m.duration));
    return { x: scrollX, y: scrollY, inner, path, typed, media: media?.currentTime ?? 0 };
    """
    /// Runs in every page and remembers which fields the user typed in. A frame inside the page only reports that it happened.
    static let watchTyping = """
    const seen = new WeakSet();
    globalThis.typed = [];
    addEventListener('input', e => {
      const field = e.composedPath()[0];
      if (!e.isTrusted || seen.has(field)) return;
      seen.add(field);
      if (window === top) typed.push(new WeakRef(field)); else webkit.messageHandlers.typed.postMessage(0);
    }, true);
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
    let done = false, end = Infinity, player;
    const rewind = () => {
      player = [...document.querySelectorAll('video,audio')].find(m => m.readyState >= 1 && m.duration > media);
      if (player) player.currentTime = media;
    };
    for (const e of ['wheel', 'pointerdown', 'keydown', 'touchstart']) addEventListener(e, () => done = true, { capture: true, once: true, passive: true });
    while (!done && performance.now() < Math.min(end, 15000)) {
      if (document.readyState === 'complete' && end === Infinity) end = performance.now() + 3000;
      if (document.readyState !== 'loading' && !there()) go();
      if (media && !player) rewind();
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
    var arguments: [String: Any] { ["x": x, "y": y, "inner": inner, "path": path, "media": media] }
}

/// A tab is new (no page yet), awake, asleep, or waking. While it wakes, its last picture covers the page.
@MainActor final class Tab: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static var count: UInt64 = 0
    let id: UInt64 = { count += 1; return count }()
    unowned let browser: BrowserWindow
    private(set) var webView: WKWebView?
    private(set) var saved: Saved?
    /// How the page last looked, taken when the user left it.
    var picture: Picture?
    /// The web view has painted something worth showing, so the picture can go.
    private(set) var isReady = false
    private(set) var icon: NSImage?
    /// When the user last looked at it. Stands still while the Mac sleeps.
    var lastSeen = CACurrentMediaTime()
    /// Asked when the user leaves the tab, so that putting it to sleep later does not have to wake its process.
    private var place: Place?
    private var hasTyped = false
    var typedInFrame = false
    private var isDocument = false
    private var nextIsDocument = false
    private var crashes: [Double] = []
    /// The page's process died twice in a row, so it is not loaded again by itself.
    private(set) var isBroken = false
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
        isBroken = false
        picture = nil
        isReady = true
        webView?.load(URLRequest(url: url))
    }

    // MARK: Sleep and wake

    /// Remembers what sleeping will need, while the page is still awake.
    func note() async {
        lastSeen = CACurrentMediaTime()
        guard let view = webView, isReady else { return }
        let at = try? await view.callAsyncJavaScript(Place.find, contentWorld: .defaultClient) as? [String: Any]
        guard webView === view, let at else { return }
        place = Place(x: at["x"] as? Double ?? 0, y: at["y"] as? Double ?? 0, inner: at["inner"] as? Double ?? 0,
                      media: at["media"] as? Double ?? 0, path: at["path"] as? [Int] ?? [])
        hasTyped = at["typed"] as? Bool ?? false
    }

    /// Gives the page's memory back. Asks the page nothing, so it also works for a page whose process is gone.
    func sleep() {
        guard let view = webView, saved == nil, let url = view.url else { return }
        saved = Saved(url: url, title: title, session: view.interactionState, place: place)
        drop()
    }

    /// Why this tab must stay awake, or nothing.
    func protection() async -> String? {
        guard let view = webView else { return nil }
        if self === browser.selected { return "in use" }
        if !isReady || view.isLoading { return "loading" }
        if view.cameraCaptureState != .none || view.microphoneCaptureState != .none { return "camera or microphone" }
        if view.fullscreenState != .notInFullscreen { return "full screen" }
        if isDocument { return "PDF" }
        if hasTyped || typedInFrame { return "typed text" }
        return await isPlaying(view) ? "playing" : nil
    }

    /// The public question answers "playing" for paused sound and muted video too (macOS 27), so it is only the fallback.
    private func isPlaying(_ view: WKWebView) async -> Bool {
        let exact = ["_isPlayingAudio", "_isPictureInPictureActive"].filter { view.responds(to: Selector($0)) }
        if exact.count == 2 { return exact.contains { view.value(forKey: $0) as? Bool == true } }
        return await view.requestMediaPlaybackState() == .playing
    }

    var process: pid_t { (webView?.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0 }

    /// What the page's process uses, compressed and swapped memory included.
    var megabytes: Int {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process, RUSAGE_INFO_V4, $0) }
        }
        return process > 0 && ok == 0 ? Int(info.ri_phys_footprint / 1_048_576) : 0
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
        guard let saved, webView == nil, !isBroken else { return }
        attach(browser.takeWebView())
        if let session = saved.session { webView!.interactionState = session }
        if saved.session == nil || webView!.url == nil { webView!.load(URLRequest(url: saved.url)) }
        // Never leave the picture up for good, whatever the page does.
        deadline = Task { try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { finish() } }
    }

    /// The user asked to try a broken page once more.
    func retry() {
        isBroken = false
        crashes = []
        wake()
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
    private func revealWhenPainted(_ view: WKWebView, _ place: Place?) {
        didPaint = false
        watch?.cancel()
        if let place { Task { _ = try? await view.callAsyncJavaScript(Place.hold, arguments: place.arguments, contentWorld: .defaultClient) } }
        watch = Task {
            _ = try? await view.callAsyncJavaScript(place == nil ? Place.twoFrames : Place.restore, arguments: place?.arguments ?? [:], contentWorld: .defaultClient)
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
        (hasTyped, typedInFrame, isDocument) = (false, false, nextIsDocument)
        if let saved { revealWhenPainted(webView, saved.place) }
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame { nextIsDocument = response.response.mimeType == "application/pdf" }
        return .allow
    }
    /// WebKit encrypts the keys that pages store with one key of the app. Without this it keeps that in the keychain,
    /// which asks for the user's password after every new build, because the ad-hoc signature is different then.
    @objc(_webCryptoMasterKeyForWebView:completionHandler:)
    func masterKey(for view: WKWebView, done: @escaping (Data?) -> Void) {
        done(view.configuration.websiteDataStore.isPersistent ? MasterKey.kept : MasterKey.passing)
    }

    /// WebKit would load a visible page again by itself, but not a hidden one, which then comes back blank.
    /// Handling it here gives both the same treatment.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        if saved == nil { sleep() } else { drop() }
        guard self === browser.selected else { return }
        let now = CACurrentMediaTime()
        crashes = crashes.filter { now - $0 < 30 } + [now]
        isBroken = crashes.count > 1
        browser.selectedPageDied(self)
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
