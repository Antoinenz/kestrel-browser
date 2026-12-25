import Network
import UniformTypeIdentifiers
import WebKit

/// Two ways to have a page again without its site: a web archive made on purpose, and the disk cache as it is.
@MainActor enum Archive {
    static let folder = Persistence.folder
    static let local = ["http://localhost:47655/article", "http://localhost:47655/app-fresh", "http://localhost:47655/app-no-store", "http://localhost:47655/drawn"]
    static let real = ["https://en.wikipedia.org/wiki/Kestrel", "https://developer.mozilla.org/en-US/docs/Web/API/Window", "https://github.com/WebKit/WebKit",
                       "https://www.bbc.com/news", "https://www.youtube.com/@NASA/videos"]

    static func check() async {
        let site = Site()
        await site.start()
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await Profile.reset()
        _ = await Relaunch.step("archive-write", "local")
        await site.stop()
        _ = await Relaunch.step("archive-read", "local")
        await Profile.reset()
        _ = await Relaunch.step("archive-write", "real")
        _ = await Relaunch.step("archive-read", "real")
        await Profile.reset()
    }

    static func facts(_ page: Page) async -> String {
        let f = await page.js("""
        return {text: document.body.innerText.length, pictures: [...document.images].filter(i => i.complete && i.naturalWidth).length, all: document.images.length,
                height: document.scrollingElement.scrollHeight, y: Math.round(scrollY), address: location.href, runs: window.runs ?? -1, visits: (() => { try { return localStorage.visits ?? '-' } catch { return 'refused' } })(),
                typed: document.querySelector('input#name')?.value ?? '-', drawing: (() => { const c = document.querySelector('canvas#c'); return c ? c.getContext('2d').getImageData(5, 5, 1, 1).data[3] : -1 })()};
        """) as? [String: Any]
        guard let f else { return "no answer" }
        let v = { (k: String) in "\(f[k] ?? "?")" }
        var line = "\(v("text")) letters, \(v("pictures")) of \(v("all")) pictures, height \(v("height")), at \(v("y"))"
        if v("address").contains("localhost") || v("address").hasPrefix("about") { line += ", script ran \(v("runs")), visits \(v("visits")), typed \(v("typed")), drawing \(v("drawing"))" }
        return line
    }
    /// For looking at them: `PICTURES=/some/folder`.
    static func picture(_ page: Page, _ name: String) async {
        guard let to = ProcessInfo.processInfo.environment["PICTURES"], let image = try? await page.web.takeSnapshot(configuration: nil),
              let data = image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(filePath: to).appending(path: name + ".png"))
    }
    static func name(_ address: String) -> String { let u = URL(string: address)!; return u.host() == "localhost" ? u.lastPathComponent : u.host()! }
    static func archive(_ web: WKWebView) async -> Data? {
        await withCheckedContinuation { done in web.createWebArchiveData { done.resume(returning: try? $0.get()) } }
    }

    static func write(_ args: [String]) async {
        let store = WKWebsiteDataStore(forIdentifier: Profile.a)
        for address in args[0] == "local" ? local : real {
            let before = Cache.size(Profile.a), page = Page(store)
            await page.navigate { $0.load(URLRequest(url: URL(string: address)!)) }
            await wait(args[0] == "local" ? 700 : 4000)
            await page.js("""
            const name = document.querySelector('input#name'); if (name) name.value = 'Red kite';
            const c = document.querySelector('canvas#c'); if (c) c.getContext('2d').fillRect(0, 0, 100, 100);
            scrollTo(0, 600);
            """)
            await wait(1500)
            print("\n\(name(address)): \(page.failure ?? "loaded")\n  live:    \(await facts(page))")
            await picture(page, name(address) + "-1-live")
            var times: [Double] = [], data: Data?
            for _ in 0..<5 { let t = now(); data = await archive(page.web); times.append(now() - t) }
            try? data?.write(to: folder.appending(path: name(address) + ".webarchive"))
            try? (page.web.interactionState as? Data)?.write(to: folder.appending(path: name(address) + ".session"))
            let packed = data.flatMap { try? ($0 as NSData).compressed(using: .lzfse) }?.count ?? 0
            await wait(1500)
            print("  archive: \((data?.count ?? 0) / 1000) KB (\(packed / 1000) KB packed), making it \(Stats(times)) ms; the disk cache grew by \(Cache.size(Profile.a) - before) MB")
            page.close()
        }
        await wait(2000)
    }

    /// The real sites are cut off by a proxy that does not exist, set on the data store.
    static func read(_ args: [String]) async {
        let nowhere = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: 9))
        let saved = WKWebsiteDataStore(forIdentifier: Profile.a)
        func empty() -> WKWebsiteDataStore { let s = WKWebsiteDataStore.nonPersistent(); if args[0] == "real" { s.proxyConfigurations = [nowhere] }; return s }
        if args[0] == "real" {
            saved.proxyConfigurations = [nowhere]
            let cut = Page(saved), open = Page(WKWebsiteDataStore(forIdentifier: Profile.b))
            for page in [cut, open] { await page.navigate { $0.load(URLRequest(url: URL(string: "https://example.org")!)) } }
            print("\nexample.org in A, whose proxy does not exist: \(cut.failure ?? "loaded"); in B, without a proxy: \(open.failure ?? "loaded")")
            cut.close(); open.close()
        }
        for address in args[0] == "local" ? local : real {
            print("\n\(name(address)), without its site")
            for way in ["archive", "archive, scripts off", "session and disk cache"] {
                let page = Page(way.hasPrefix("archive") ? empty() : saved)
                if way.contains("off") { page.web.configuration.defaultWebpagePreferences.allowsContentJavaScript = false }
                let start = now()
                if way.hasPrefix("archive") {
                    guard let data = try? Data(contentsOf: folder.appending(path: name(address) + ".webarchive")) else { print("  no archive"); continue }
                    await page.navigate { $0.load(data, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: URL(string: address)!) }
                } else {
                    guard let state = try? Data(contentsOf: folder.appending(path: name(address) + ".session")) else { continue }
                    await page.navigate { $0.interactionState = state }
                }
                let took = now() - start
                await wait(args[0] == "local" ? 700 : 3000)
                print(String(format: "  %@: %@ after %.0f ms; ", way, page.failure ?? "loaded", took) + (await facts(page)))
                await picture(page, name(address) + "-" + (way == "archive" ? "2-archive" : way.hasPrefix("archive") ? "3-archive-no-scripts" : "4-cache"))
                page.close()
            }
        }
    }

    /// Text typed into a form, waking in the same run and after a restart.
    static func typed(_ args: [String]) async {
        let store = WKWebsiteDataStore(forIdentifier: Profile.a), file = folder.appending(path: "typed")
        func wake(_ state: Any) async -> String {
            let page = Page(store)
            await page.navigate { $0.interactionState = state }
            await wait(300)
            return "'\(await page.js("return document.querySelector('input#name')?.value ?? 'no field'") ?? "-")', at \(await page.js("return scrollY") ?? "-")"
        }
        if args[0] == "read" { print("  the same state after a restart: \(await wake(try! Data(contentsOf: file)))"); return }
        let page = Page(store)
        await page.load("/article")
        await page.js("document.querySelector('input#name').value = 'Red kite'; scrollTo(0, 600)")
        await wait(1500)
        print("typed text, state taken while the tab is in front: \(await wake(page.web.interactionState!))")
        // WebKit writes down what was typed when the page leaves the screen.
        page.web.removeFromSuperview()
        await wait(300)
        let state = page.web.interactionState as! Data
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try! state.write(to: file)
        print("  taken after it left the window: \(await wake(state))")
        await wait(2000)
    }
}
