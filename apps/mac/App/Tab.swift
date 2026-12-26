import AppKit
import WebKit

/// A tab is new (no page yet), awake, asleep, or waking. While it wakes, its last picture covers the page.
final class Tab: NSObject {
    let id: UInt64
    weak var owner: BrowserWindow?
    private(set) var webView: WKWebView?
    private(set) var saved: SavedPage?
    private var savedTitle = ""
    /// A tab from the last time the app ran. What WebKit needs to bring it back is still on disk.
    private var isOnDisk = false
    var isPinned = false
    /// By the user, whatever page is in it.
    var isMuted = false
    /// It plays something that can be heard, or could if it was not muted.
    private(set) var isHeard = false
    private var ear: Watch?
    /// What it shows instead of a page.
    var source: PageSource?

    /// How the page last looked, taken when the user left it.
    var picture: Picture?
    /// The web view has painted something worth showing, so the picture can go.
    private(set) var isReady = false
    /// When the user last looked at it. Stands still while the Mac sleeps.
    private(set) var lastSeen = CACurrentMediaTime()

    /// Why there is a message instead of the page.
    enum Trouble { case crashed, failed(URL, String, SecTrust? = nil) }
    private(set) var trouble: Trouble?
    private var crashes: [Double] = []
    /// Who answered for each host and port, as long as the page loads.
    var servers: [String: SecTrust] = [:]

    /// Asked when the user leaves the tab, so that putting it to sleep later does not have to wake its process.
    private var place: Place?
    private var hasTyped = false
    /// What was typed lately, in case the page crashes. Only in memory, and never from password fields.
    private var texts: [Any] = []
    private var lost: [Any] = []
    var typedInFrame = false
    /// A PDF, not a web page.
    private(set) var isDocument = false
    /// What the pointer was over last, for the context menu.
    var pointed: (link: URL?, image: URL?)
    var nextIsDocument = false
    /// Messages the page has shown since it was loaded.
    var dialogs = 0
    /// The user does not want any more of them.
    var isMuzzled = false

    private var visited: URL?
    private var didPaint = false
    private var observers: [NSKeyValueObservation] = []
    private var watch: Task<Void, Never>?
    private var deadline: Task<Void, Never>?

    init(id: UInt64, owner: BrowserWindow) { (self.id, self.owner) = (id, owner) }

    /// A tab from the last time.
    convenience init(id: UInt64, owner: BrowserWindow, url: URL?, title: String, pinned: Bool, idle: Double) {
        self.init(id: id, owner: owner)
        saved = url.map { SavedPage(url: $0) }
        savedTitle = title
        isOnDisk = true
        isPinned = pinned
        lastSeen -= max(0, idle)
    }

    var isAsleep: Bool { saved != nil && webView == nil }
    var isLoading: Bool { webView?.isLoading ?? false }
    /// Worth a sign in the strip. Not while a picture stands in for the page, or when the page wakes before anyone asked for it.
    var showsLoading: Bool { isLoading && (saved == nil || picture == nil && self === owner?.selected) }
    var url: URL? {
        if case .failed(let url, _, _) = trouble { return url }
        return saved?.url ?? webView?.url
    }
    var title: String {
        if let source, source.url == url { return source.title }
        if saved != nil, !savedTitle.isEmpty { return savedTitle }
        if saved == nil, trouble == nil, let title = webView?.title, !title.isEmpty { return title }
        guard let url else { return webView == nil ? String(localized: "New Tab") : String(localized: "Loading…") }
        return url.host() ?? url.lastPathComponent
    }
    var zoom: CGFloat = 1 { didSet { webView?.pageZoom = zoom } }

    // MARK: Pages

    func attach(_ view: WKWebView) {
        webView = view
        view.navigationDelegate = self
        view.uiDelegate = self
        view.pageZoom = zoom
        observers = [view.observe(\.title) { [weak self] _, _ in self?.changed() },
                     view.observe(\.url) { [weak self] _, _ in self?.changed() },
                     view.observe(\.canGoBack) { [weak self] _, _ in self?.changed() },
                     view.observe(\.canGoForward) { [weak self] _, _ in self?.changed() },
                     view.observe(\.isLoading) { [weak self] _, _ in self?.changed() }]
        ear = Watch(view, "_isPlayingAudio") { [weak self] in self?.listen() }
        hush()
    }
    private func listen() {
        let now = webView?.value(forKey: "_isPlayingAudio") as? Bool ?? false
        guard now != isHeard else { return }
        isHeard = now
        owner?.soundChanged(self)
    }
    private nonisolated func changed() {
        MainActor.assumeIsolated {
            if !isLoading { visit() }
            owner?.tabChanged(self)
        }
    }

    /// A tab that a page opened. WebKit loads its page itself.
    func adopt(_ view: WKWebView) {
        attach(view)
        isReady = true
    }

    func load(_ request: URLRequest) {
        guard let url = request.url, let owner else { return }
        // Extensions have web views of their own.
        if webView != nil, (webView?.url?.scheme == "webkit-extension") != (url.scheme == "webkit-extension") { drop() }
        if webView == nil { attach(owner.webView(for: url)) }
        (saved, trouble, picture, place, lost) = (nil, nil, nil, nil, [])
        isOnDisk = false
        isReady = true
        if url.isFileURL { webView!.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) } else { webView!.load(request) }
    }

    /// `isFresh` asks the site for everything again, whatever is still here.
    func reload(isFresh: Bool = false) {
        switch trouble {
        case .crashed: (trouble, crashes) = (nil, []); wake()
        case .failed(let url, _, _): if saved == nil { load(URLRequest(url: url)) } else { trouble = nil; wake() }
        case nil: if webView?.url != nil { _ = isFresh ? webView?.reloadFromOrigin() : webView?.reload() }
        }
        owner?.tabTurned(self)
    }

    /// Opens the page although nobody vouches for its server.
    func trustServer() {
        guard case .failed(let url, _, let trust?) = trouble else { return }
        owner?.profile.certificates.accept(trust, at: Certificates.place(url))
        reload()
    }

    func distrustServer() {
        guard let url = webView?.url, let trust = webView?.serverTrust else { return }
        owner?.profile.certificates.refuse(trust, at: Certificates.place(url))
        fail(.failed(url, "", trust))
    }

    /// A page that could not be opened lies over the one before it, which is still there.
    var canGoBack: Bool { hidesPage || webView?.canGoBack ?? false }
    func goBack() {
        guard hidesPage else { webView?.goBack(); return }
        trouble = nil
        owner?.tabTurned(self)
    }
    /// Where back and forward lead, the nearest first.
    var pagesBefore: [WKBackForwardListItem] {
        guard let list = webView?.backForwardList else { return [] }
        return (hidesPage ? [list.currentItem].compactMap(\.self) : []) + list.backList.reversed()
    }
    var pagesAfter: [WKBackForwardListItem] { webView?.backForwardList.forwardList ?? [] }
    func go(to page: WKBackForwardListItem) {
        if hidesPage, page == webView?.backForwardList.currentItem { goBack() } else { webView?.go(to: page) }
    }
    private var hidesPage: Bool { if case .failed = trouble { saved == nil && webView?.url != nil } else { false } }

    /// Web apps change the address without loading a page, so this is called for every new one.
    private func visit() {
        guard saved == nil, trouble == nil, let view = webView, let url = view.url, url.scheme?.hasPrefix("http") == true, !same(url, visited) else { return }
        visited = url
        Task { [weak self] in
            // Such a page sets its title a moment later.
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, let owner, same(view.url, url) else { return }
            owner.profile.core.recordVisit(url: url.absoluteString, title: view.title ?? "")
            await owner.profile.icons.find(for: view, at: url)
            owner.tabChanged(self)
        }
    }
    private func same(_ a: URL?, _ b: URL?) -> Bool {
        a?.absoluteString.prefix { $0 != "#" } == b?.absoluteString.prefix { $0 != "#" }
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
        texts = at["texts"] as? [Any] ?? []
    }

    /// Something was typed or scrolled in the page. It says so at most once a second.
    func touched() { if self === owner?.selected { Task { await note() } } }

    /// What would bring the page back now. WebKit adds the scroll position and typed text when a page leaves the window.
    private var page: SavedPage? {
        guard saved == nil, let view = webView, let url = view.url ?? url else { return saved }
        return SavedPage(url: url, session: view.interactionState as? Data, place: place, zoom: zoom)
    }
    /// The same, for the disk.
    var state: Data? { isOnDisk ? nil : page?.data }

    /// Gives the page's memory back. Asks the page nothing, so it also works for a page whose process is gone.
    func sleep() {
        guard webView != nil, saved == nil, let page else { return }
        (savedTitle, saved) = (title, page)
        drop()
    }

    /// Why this tab must stay awake, or nothing.
    func protection() async -> String? {
        guard let view = webView else { return nil }
        if self === owner?.selected { return "in use" }
        if !isReady || view.isLoading { return "loading" }
        if view.cameraCaptureState != .none || view.microphoneCaptureState != .none { return "camera or microphone" }
        if view.fullscreenState != .notInFullscreen { return "full screen" }
        if isDocument { return "PDF" }
        if hasTyped || typedInFrame { return "typed text" }
        return await isPlaying(view) ? "playing" : nil
    }

    var playsSound: Bool {
        guard let webView, webView.responds(to: Selector(("_isPlayingAudio"))) else { return false }
        return webView.value(forKey: "_isPlayingAudio") as? Bool == true
    }

    /// The public question answers "playing" for paused sound and muted video too (macOS 27), so it is only the fallback.
    private func isPlaying(_ view: WKWebView) async -> Bool {
        let exact = ["_isPlayingAudio", "_isPictureInPictureActive"].filter { view.responds(to: Selector($0)) }
        if exact.count == 2 { return exact.contains { view.value(forKey: $0) as? Bool == true } }
        return await view.requestMediaPlaybackState() == .playing
    }

    var process: pid_t {
        guard let webView, webView.responds(to: Selector(("_webProcessIdentifier"))) else { return 0 }
        return (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
    }

    /// Pages of the same site often do, and then what it uses can't be told apart.
    var sharesProcess: Bool {
        let mine = process
        return mine > 0 && owner?.session.windows.flatMap(\.tabs).contains { $0 !== self && $0.process == mine } ?? false
    }
    private var usage: rusage_info_v4? {
        var info = rusage_info_v4()
        let process = process
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process, RUSAGE_INFO_V4, $0) }
        }
        return process > 0 && ok == 0 ? info : nil
    }
    /// What the page's process uses, compressed and swapped memory included.
    var megabytes: Int { usage.map { Int($0.ri_phys_footprint / 1_048_576) } ?? 0 }
    /// For how many seconds the page's process has kept a processor core busy.
    var processorTime: Double { usage.map { Double($0.ri_user_time + $0.ri_system_time) * Self.tick } ?? 0 }
    private static let tick: Double = {
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()

    func drop() {
        watch?.cancel()
        deadline?.cancel()
        (observers, ear, isHeard) = ([], nil, false)
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView?.end()
        webView = nil
        isReady = false
        owner?.tabChanged(self)
    }

    /// Starts loading the page again. It is not shown until `isReady`.
    func wake() {
        guard webView == nil, trouble == nil, let owner, var page = saved else { return }
        if isOnDisk {
            isOnDisk = false
            // From an earlier page if the app stopped before it could write the last one.
            if let kept = owner.storedPage(of: self), kept.url == page.url { (page, saved) = (kept, kept) }
        }
        zoom = page.zoom
        visited = page.url
        let view = owner.webView(for: page.url)
        attach(view)
        if let session = page.session { view.interactionState = session }
        // One that was kept ready has a blank page, and so an address.
        if page.session == nil || view.url == nil { load(page.url, in: view) }
        // Never leave the picture up for good, whatever the page does.
        deadline = Task { try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { finish() } }
    }
    private func load(_ url: URL, in view: WKWebView) {
        if url.isFileURL { view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) } else { view.load(URLRequest(url: url)) }
    }

    /// Back to sleep when a wake turns out not to be needed.
    func cancelWake() { if saved != nil, webView != nil { drop() } }

    /// The user is trying to use the page, so stop waiting for it to look right.
    func hurry() { if didPaint { finish() } }

    private func finish() {
        guard saved != nil, webView != nil else { return }
        watch?.cancel()
        deadline?.cancel()
        saved = nil
        isReady = true
        owner?.tabReady(self)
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

    // MARK: What WebKit tells

    func committed(_ view: WKWebView) {
        (hasTyped, typedInFrame, isDocument) = (false, false, nextIsDocument)
        (dialogs, isMuzzled) = (0, false)
        servers = [:]
        // It may be at another site now.
        hush()
        if trouble != nil {
            trouble = nil
            owner?.tabTurned(self)
        }
        texts = []
        if let saved { revealWhenPainted(view, saved.place) }
        if !lost.isEmpty {
            let lost = lost
            self.lost = []
            Task { _ = try? await view.callAsyncJavaScript(Place.retype, arguments: ["texts": lost], contentWorld: .defaultClient) }
        }
    }

    func failed(_ error: any Error, at url: URL?) {
        let error = error as NSError
        // Stopped by the user, replaced by another page, or turned into a download.
        let isHarmless = error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled || error.domain == "WebKitErrorDomain" && [102, 204].contains(error.code)
        guard !isHarmless, let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? url else { return finish() }
        // Expired, for another name, or from nobody macOS knows.
        let isStrange = error.domain == NSURLErrorDomain && (NSURLErrorServerCertificateNotYetValid...NSURLErrorServerCertificateHasBadDate).contains(error.code)
        fail(.failed(url, error.localizedDescription, isStrange ? servers[Certificates.place(url)] : nil))
    }
    func fail(_ why: Trouble) {
        trouble = why
        // Still asleep then, with everything it needs for another try.
        if saved != nil { drop() }
        owner?.tabTurned(self)
    }

    /// Part of the page has arrived, so what there is stays.
    func stopped(_ error: any Error) { finish() }

    /// WebKit would load a visible page again by itself, but not a hidden one, which then comes back blank.
    /// Handling it here gives both the same treatment.
    func died() {
        lost = texts
        if saved == nil { sleep() } else { drop() }
        guard self === owner?.selected else { return }
        let now = CACurrentMediaTime()
        crashes = crashes.filter { now - $0 < 30 } + [now]
        if crashes.count > 1 { trouble = .crashed }
        picture = nil
        wake()
        owner?.tabTurned(self)
    }
}
