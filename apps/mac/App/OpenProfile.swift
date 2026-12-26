import BrowserCore
import WebKit

/// A profile in use: its own cookies and site data, history, icons, and a web view kept ready.
final class OpenProfile {
    /// Nothing for private windows, which leave nothing on disk.
    let id: Int64?
    let core: Core
    /// Where its bookmarks are. Private windows use those of the profile they were opened from.
    let marks: Core
    let store: WKWebsiteDataStore
    let icons: Icons
    /// Nothing for private windows.
    let extensions: Extensions?
    let certificates: Certificates
    /// Hosts whose tabs make no sound, until the app quits.
    var mutedSites: Set<String> = []
    private let pageKey: PageKey
    /// A web view with a blank page loaded, so its process is already running.
    private var spare: WKWebView?
    private var refill: Task<Void, Never>?

    init(_ info: Profile, storage: Storage, folder: URL) {
        id = info.id
        core = storage.core(profile: info.id)
        marks = core
        store = UUID(uuidString: info.data).map { WKWebsiteDataStore(forIdentifier: $0) } ?? .nonPersistent()
        icons = Icons(folder: folder.appending(path: "Icons/\(info.data)"))
        pageKey = PageKey(file: folder.appending(path: "Keys/\(info.data)"))
        certificates = Certificates(file: folder.appending(path: "Certificates/\(info.data).json"))
        extensions = Extensions(id: UUID(uuidString: info.data), store: store, file: folder.appending(path: "Extensions/\(info.data).json"))
        refillSpare(after: .milliseconds(500))
    }

    /// For private windows.
    init(marks: Core) {
        self.marks = marks
        id = nil
        core = Core()
        store = .nonPersistent()
        icons = Icons(folder: nil)
        pageKey = PageKey(file: nil)
        certificates = Certificates(file: nil)
        extensions = nil
        refillSpare(after: .milliseconds(300))
    }

    /// For the few things the app asks the web itself: icons and search suggestions. Sends and keeps no cookies.
    static let web: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 15
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) " + safari]
        return URLSession(configuration: c)
    }()

    // MARK: Web views

    func webView(size: NSSize, for url: URL? = nil) -> WKWebView {
        // The pages of an extension only load in a web view made for them.
        if let url, url.scheme == "webkit-extension", let own = extensions?.controller.extensionContext(for: url)?.webViewConfiguration {
            return dress(PageView(frame: NSRect(origin: .zero, size: size), configuration: own))
        }
        defer { refillSpare(after: .milliseconds(300)) }
        // While its blank page is still loading, that page can win over the one that is asked for.
        if let view = spare, !view.isLoading {
            spare = nil
            view.setFrameSize(size)
            return view
        }
        let view = make()
        view.setFrameSize(size)
        return view
    }

    /// Gives its memory back when there is little left. The next new page makes another.
    func dropSpare() {
        refill?.cancel()
        spare?.end()
        spare = nil
    }
    isolated deinit { dropSpare() }

    private func refillSpare(after delay: Duration) {
        refill?.cancel()
        refill = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, spare == nil else { return }
            spare = make()
            spare?.loadHTMLString("", baseURL: nil)
        }
    }

    private func make() -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        c.webExtensionController = extensions?.controller
        c.setURLSchemeHandler(SourceReader(), forURLScheme: PageSource.scheme)
        c.preferences.isElementFullscreenEnabled = true
        // Pages open tabs only after a click.
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Like Safari. It also keeps a tab silent that wakes because the pointer rests on it.
        c.mediaTypesRequiringUserActionForPlayback = .audio
        c.applicationNameForUserAgent = Self.safari
        c.userContentController.addUserScript(WKUserScript(source: Place.watch, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        c.userContentController.add(PageWatcher(), contentWorld: .defaultClient, name: "touched")
        let add = Selector(("_addUserStyleSheet:"))
        if let slim = Self.slimBar, c.userContentController.responds(to: add) { c.userContentController.perform(add, with: slim) }
        // For Inspect Element in the context menu.
        if c.preferences.responds(to: Selector(("_setDeveloperExtrasEnabled:"))) { c.preferences.setValue(true, forKey: "developerExtrasEnabled") }
        return dress(PageView(frame: NSRect(x: 0, y: 0, width: 1200, height: 750), configuration: c))
    }

    private func dress(_ view: PageView) -> PageView {
        #if DEBUG
        // The window of the checks lies behind others, where WebKit would not draw its pages.
        if Session.isCheck { view.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        #endif
        view.isInspectable = true
        view.allowsBackForwardNavigationGestures = true
        view.allowsMagnification = true
        return view
    }

    /// A slim scrollbar beside the page, unless the page asks for another. For those with a mouse, whose bars are always
    /// there. WebKit has no public way to add the user's own style.
    private static let slimBar: AnyObject? = {
        let start = Selector(("initWithSource:forMainFrameOnly:"))
        guard let kind = NSClassFromString("_WKUserStyleSheet") as? NSObject.Type, kind.instancesRespond(to: start),
              let make = class_getMethodImplementation(kind, start), let empty = (kind as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() else { return nil }
        typealias Make = @convention(c) (AnyObject, Selector, NSString, Bool) -> Unmanaged<AnyObject>
        return unsafeBitCast(make, to: Make.self)(empty, start, ":root { scrollbar-width: thin }", true).takeRetainedValue()
    }()

    /// Sites look for this and otherwise send pages for old or unknown browsers. Safari's version is macOS's.
    private static let safari: String = {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let version = system.majorVersion >= 26 ? "\(system.majorVersion).\(system.minorVersion)" : "18.4"
        return "Version/\(version) Safari/605.1.15"
    }()

    func masterKey() async -> Data? { await pageKey.value }
}

/// Hears from pages that something was typed or scrolled there.
private final class PageWatcher: NSObject, WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let tab = message.webView?.navigationDelegate as? Tab else { return }
        if message.body as? Int == 0 { tab.typedInFrame = true } else { tab.touched() }
    }
}
