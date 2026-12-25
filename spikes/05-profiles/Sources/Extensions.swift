import WebKit

/// The extensions of one profile: a controller of its own, tied to the profile's data store.
@MainActor final class ExtensionHost: NSObject, WKWebExtensionControllerDelegate, WKWebExtensionWindow {
    enum Tie: String, CaseIterable { case nothing = "nothing set", cookies = "defaultWebsiteDataStore set", pages = "webViewConfiguration set", both = "both set" }
    let controller: WKWebExtensionController
    let store: WKWebsiteDataStore
    private(set) var pages: [Page] = []
    /// Names only. The content of some messages is secret.
    private(set) var messages: [String] = []

    init(_ id: UUID, tie: Tie = .both) {
        store = WKWebsiteDataStore(forIdentifier: id)
        let c = WKWebExtensionController.Configuration(identifier: id)
        if tie == .cookies || tie == .both { c.defaultWebsiteDataStore = store }
        if tie == .pages || tie == .both {
            let pages = WKWebViewConfiguration()
            pages.websiteDataStore = store
            c.webViewConfiguration = pages
        }
        controller = WKWebExtensionController(configuration: c)
        super.init()
        controller.delegate = self
        controller.didOpenWindow(self)
    }

    static let ubol = ("/Applications/uBlock Origin Lite.app/Contents/PlugIns/uBlock Origin Lite Extension.appex", "net.raymondhill.uBlock-Origin-Lite.Extension (WY4R6PNRF6)")
    static let proton = ("/Applications/Proton Pass for Safari.app/Contents/PlugIns/Safari Extension.appex", "me.proton.pass.catalyst.safari-extension (2SB5Z68H26)")
    static func read(_ installed: (path: String, id: String)) async throws -> WKWebExtension { try await WKWebExtension(appExtensionBundle: Bundle(path: installed.path)!) }
    static func probe() async throws -> WKWebExtension { try await WKWebExtension(resourceBaseURL: URL(filePath: Bundle.main.path(forResource: "TestExtension", ofType: nil)!, directoryHint: .isDirectory)) }

    /// Grants what the manifest asks for. The identifiers are the same in every profile, as they have to be for Proton Pass.
    @discardableResult func load(_ ext: WKWebExtension, id: String) throws -> WKWebExtensionContext {
        let context = WKWebExtensionContext(for: ext)
        context.uniqueIdentifier = id
        context.baseURL = URL(string: "webkit-extension://\(id.prefix { $0 != " " }.lowercased())")!
        for p in ext.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: p) }
        for m in ext.allRequestedMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: m) }
        try controller.load(context)
        return context
    }
    func page() -> Page {
        let page = Page(store, extensions: controller)
        page.host = self
        pages.append(page)
        controller.didOpenTab(page)
        return page
    }
    func close() {
        for p in pages { controller.didCloseTab(p); p.close() }
        pages = []
        for c in controller.extensionContexts { try? controller.unload(c) }
    }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { pages }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { pages.last }
    func webExtensionController(_ c: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [self] }
    func webExtensionController(_ c: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { self }
    func webExtensionController(_ c: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        messages.append("(wants a tab: \(configuration.url?.host() ?? "-"))")
        completionHandler(nil, CocoaError(.featureUnsupported))
    }
    func webExtensionController(_ c: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier id: String?,
                                for context: WKWebExtensionContext, replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        let object = (message as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? message as? [String: Any]
        messages.append(object?.keys.first ?? "?")
        replyHandler(nil, nil)
    }
}

@MainActor enum Extensions {
    static func ask(_ page: Page, _ what: String, _ more: [String: Any] = [:]) async -> String {
        let answer = await page.js("""
        if (!document.documentElement.dataset.probe) return 'no extension';
        return await new Promise(done => {
          addEventListener('message', function hear(e) { if ('answer' in e.data) { removeEventListener('message', hear); done(e.data.answer) } });
          postMessage({ask}, '*');
        });
        """, ["ask": more.merging(["do": what]) { a, _ in a }])
        return answer as? String ?? "nothing"
    }

    static func place(_ context: WKWebExtensionContext?) -> String {
        guard let store = context?.webViewConfiguration?.websiteDataStore else { return "?" }
        return store.identifier.map { "profile \($0.uuidString.suffix(1))" } ?? "the default store"
    }

    /// With our own small extension: which profile has it, what it stores, and whose cookies it sees.
    static func check() async {
        let site = Site()
        await site.start()
        await Profile.reset()
        let ordinary = Page(.default())
        await ordinary.load("/other")
        await ordinary.js("document.cookie = 'js_lasting=cookie-default; max-age=600'")

        for tie in ExtensionHost.Tie.allCases {
            let a = ExtensionHost(Profile.a, tie: tie), b = ExtensionHost(Profile.b, tie: tie), c = ExtensionHost(Profile.c, tie: tie)
            do { for h in [a, b] { try h.load(try await ExtensionHost.probe(), id: "probe") } } catch { print("failed: \(error)") }
            print("\n\(tie.rawValue)")
            for (name, host) in [("A", a), ("B", b), ("C, no extension", c)] {
                let page = host.page()
                await page.load("/other")
                await page.js("document.cookie = 'js_lasting=cookie-\(name.prefix(1)); max-age=600'")
                let blocked = await page.js("return await fetch('/data/silent/blocked').then(() => 'loaded', () => 'blocked')") ?? "-"
                let before = await ask(page, "get")
                _ = await ask(page, "set", ["mark": "storage-\(name)"])
                print("  \(name): rule: \(blocked); storage before writing: \(before)")
            }
            for (name, host) in [("A", a), ("B", b)] {
                let page = host.pages[0]
                print("  \(name): storage \(await ask(page, "get")); cookies API sees \(await ask(page, "cookies", ["url": Site.home.absoluteString])); its pages use \(place(host.controller.extensionContexts.first))")
            }
            if tie == .both {
                try? a.controller.unload(a.controller.extensionContexts.first!)
                for (name, host) in [("A", a), ("B", b)] {
                    let page = host.page()
                    await page.load("/other")
                    print("  after switching it off in A, \(name): rule: \(await page.js("return await fetch('/data/silent/blocked').then(() => 'loaded', () => 'blocked')") ?? "-"); storage \(await ask(page, "get"))")
                }
                for (name, host) in [("A", a), ("B", b)] {
                    let types = WKWebExtensionController.allExtensionDataTypes
                    let records = await host.controller.dataRecords(ofTypes: types)
                    print("  data records in \(name): \(records.map { "\($0.uniqueIdentifier) \($0.containedDataTypes.map(\.rawValue)) \($0.totalSizeInBytes) bytes" })")
                }
            }
            for h in [a, b, c] { h.close() }
        }
        print("\nextension files:")
        for f in Disk.all() where f.path.contains("Extension") { print("  \(Disk.short(f.path)) \(f.size / 1024) KB") }
    }
}
