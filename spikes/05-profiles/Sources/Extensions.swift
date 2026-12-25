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
    func forgetPages() { pages = [] }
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

    // MARK: What a second copy costs

    /// Each run opens one page in A and one in B and differs only in which of them has uBlock Origin Lite.
    static func checkUBOL() async {
        let site = Site()
        await site.start()
        for (title, profiles) in [("first time in both at once", "fresh-ab"), ("first time ever, in A only", "fresh-a"), ("first time in B, A done before", "b")] {
            print("\n\(title)")
            _ = await Relaunch.step("ubol", profiles)
        }
        for run in 1...3 {
            for profiles in ["-", "a", "ab"] {
                print("\nlater start \(run), in: \(profiles)")
                _ = await Relaunch.step("ubol", profiles)
            }
        }
        for id in [Profile.a, Profile.b] {
            let files = Disk.files(Disk.extensions(id))
            print("\non disk: \(files.map(\.size).reduce(0, +) / 1_048_576) MB"); files.sorted { $0.size > $1.size }.prefix(3).forEach { print("  \(Disk.short($0.path)) \($0.size / 1024) KB") }
        }
    }

    static func ubol(_ args: [String]) async {
        if args[0].hasPrefix("fresh") { await Profile.reset() }
        let launched = now()
        // `TIE="nothing set"` compares with a controller that is not tied to a profile, as in Spike 1.
        let tie = ProcessInfo.processInfo.environment["TIE"].flatMap(ExtensionHost.Tie.init) ?? .both
        let hosts = [("a", ExtensionHost(Profile.a, tie: tie)), ("b", ExtensionHost(Profile.b, tie: tie))]
        var waiting: [(String, Page, Double)] = []
        for (name, host) in hosts {
            let page = host.page()
            let start = now()
            if args[0].hasSuffix(name) || args[0].hasSuffix("ab") {
                do { try host.load(try await ExtensionHost.read(ExtensionHost.ubol), id: ExtensionHost.ubol.1) } catch { print("  failed: \(error)") }
                print(String(format: "  %@: loaded in %.0f ms", name, now() - start))
                waiting.append((name, page, start))
            }
        }
        for (_, host) in hosts { await host.pages[0].load("/other") }
        let watching = Task { await watch(from: launched) }
        defer { watching.cancel() }
        while !waiting.isEmpty {
            for (i, (name, page, start)) in waiting.enumerated().reversed() {
                if await advert(page) == "blocked" { print(String(format: "  %@: blocking after %.0f ms", name, now() - start)); waiting.remove(at: i) }
            }
            await wait(30)
        }
        var results: [String] = []
        for (name, host) in hosts { results.append("\(name) \(await advert(host.pages[0]))") }
        print("  advert script: \(results.joined(separator: ", "))")
        // uBlock Origin Lite goes on working after blocking begins. Quitting during that leaves its work undone.
        if !args[0].hasSuffix("-") {
            var last = rules(), since = now()
            while now() - since < 10_000 { await wait(500); let seen = rules(); if seen != last { last = seen; since = now() } }
            print(String(format: "  rule files stop changing after %.1f s", (since - launched) / 1000))
        }
        // By now the background scripts have gone to sleep, so runs can be compared.
        while now() - launched < 50_000 { await wait(500) }
        print("  \(Processes.line()); highest for the app \(Int(Processes.peak(getpid()))) MB")
    }
    /// With `NOTES=1`: when WebKit compiles the rules, and for which set of rules.
    private static func watch(from start: Double) async {
        var last = ""
        while !Task.isCancelled {
            let files = [Profile.a, Profile.b].flatMap { id in Disk.files(Disk.extensions(id)).map { (id.uuidString.suffix(1), $0) } }
            let state = files.filter { $0.1.path.contains("ContentRuleList") }.map { "\($0.0) \(URL(filePath: $0.1.path).lastPathComponent.replacingOccurrences(of: "DeclarativeNetRequest", with: "")) \($0.1.size >> 20) MB" }.sorted()
                + files.filter { $0.1.path.hasSuffix("State.plist") }.map { "\($0.0) \((NSDictionary(contentsOf: URL(filePath: $0.1.path))?["LastLoadedDeclarativeNetRequestHash"] as? String ?? "-").prefix(6))" }.sorted()
            let line = state.joined(separator: ", ")
            if line != last { note(String(format: "%.1f s: ", (now() - start) / 1000) + line); last = line }
            await wait(200)
        }
    }
    private static func rules() -> [String] {
        [Profile.a, Profile.b].flatMap { Disk.files(Disk.extensions($0)) }.filter { $0.path.contains("ContentRuleList") }.map { "\($0.path) \($0.size)" }.sorted()
    }
    private static func advert(_ page: Page) async -> String {
        await page.js("""
        return await new Promise(done => {
          const s = document.createElement('script');
          s.onload = () => done('loaded'); s.onerror = () => done('blocked');
          s.src = 'https://connect.facebook.net/en_US/fbevents.js?' + Math.random(); document.head.append(s);
        })
        """) as? String ?? "-"
    }

    /// Proton Pass in two profiles, without signing in. Prints the names of its native messages, never their content.
    static func checkProton() async {
        await Profile.reset()
        for (name, id) in [("A", Profile.a), ("B", Profile.b)] {
            let host = ExtensionHost(id)
            hosts.append(host)
            do {
                let context = try host.load(try await ExtensionHost.read(ExtensionHost.proton), id: ExtensionHost.proton.1)
                let start = now()
                try await context.loadBackgroundContent()
                print(String(format: "%@: background started in %.0f ms", name, now() - start))
            } catch { print("\(name) failed: \(error)") }
        }
        await wait(6000)
        for (name, host) in zip(["A", "B"], hosts) {
            let page = host.page()
            await page.navigate { $0.load(URLRequest(url: URL(string: "https://account.proton.me/login")!)) }
            await wait(3000)
            let reply = await page.js("""
            const api = globalThis.browser ?? globalThis.chrome;
            if (!api?.runtime?.sendMessage) return 'no runtime.sendMessage in the page';
            const r = await api.runtime.sendMessage(id, {type: 'pass-installed'});
            return 'type ' + r?.type;
            """, ["id": ExtensionHost.proton.1])
            let context = host.controller.extensionContexts.first
            print("\(name): \(context?.errors.count ?? -1) errors, account.proton.me gets a reply: \(reply ?? "-"), native messages: \(host.messages)")
        }
        print(Processes.line())
        for h in hosts { h.close() }
    }
    private static var hosts: [ExtensionHost] = []
}
