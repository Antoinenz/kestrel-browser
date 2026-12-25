import WebKit

/// What comes from WebKit's disk cache and what is asked again.
@MainActor enum Cache {
    static let folder = Persistence.folder
    static let kinds = Site.kinds.map(\.key)
    static let sameRun = ["again", "reload", "wake", "back", "back after wake"]
    static let online = ["again", "wake", "back after wake"]
    static let offline = ["again", "wake", "back after wake", "cache first", "cache only"]

    static func check() async {
        let site = Site()
        await site.start()
        defer { try? FileManager.default.removeItem(at: folder) }
        for run in 1...2 {
            print("\nrun \(run)")
            await Profile.reset()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = await Relaunch.step("cache-write")
            _ = await Relaunch.step("cache-read", "online")
            await site.stop()
            _ = await Relaunch.step("cache-read", "offline")
            await site.start()
        }
        let files = Disk.all().filter { $0.path.contains("/NetworkCache/") }
        print("\ncache folder: \(files.count) files, \(files.map(\.size).reduce(0, +) / 1024) KB")
        for f in files.sorted(by: { $0.path < $1.path }).prefix(6) { print("  \(Disk.short(f.path)) \(f.size)") }
        _ = await Relaunch.step("cache-worker")
    }

    static func address(_ kind: String, _ way: String) -> String { "/page/\(kind)/" + way.replacingOccurrences(of: " ", with: "-") }
    static func file(_ kind: String, _ way: String) -> URL { folder.appending(path: "\(kind) \(way)") }

    /// How the page and its three parts arrived: from the cache, confirmed by the site (304), or sent again (200).
    static func describe(_ page: Page, _ path: String, was: [String: Int]) async -> String {
        await wait(150)
        let hits = await Site.hits()
        let rest = path.dropFirst("/page/".count)
        func how(_ part: String) -> String { hits.first { $0.hasSuffix(" /\(part)/\(rest)") }.map { String($0.prefix(3)) } ?? "cache" }
        if let failure = page.failure { return "failed: \(failure)" }
        let seen = await seen(page)
        guard page.web.url?.path() == path, seen["page"] != nil else { return "wrong page: \(page.web.url?.path() ?? "-")" }
        let main = how("page"), parts = Set(["style", "script", "image"].map(how)).sorted().joined(separator: "+")
        var note = ""
        if main == "cache", seen["page"] != was["page"] { note = "?" }
        if seen["script"] == nil || seen["style"] == 0 || seen["image"] == 0 { note += " parts missing" }
        return main + "/" + parts + note
    }
    static func seen(_ page: Page) async -> [String: Int] {
        await page.js("""
        return {...(window.seen ?? {}), style: +getComputedStyle(document.body).getPropertyValue('--n') || 0, image: document.images[0]?.naturalWidth ?? 0};
        """) as? [String: Int] ?? [:]
    }
    static func table(_ title: String, _ ways: [String], _ cells: [String: [String: String]]) {
        print("\n\(title) (page/parts)")
        let pad = { (s: String, n: Int) in s.padding(toLength: max(n, s.count + 1), withPad: " ", startingAt: 0) }
        print("  " + pad("", 11) + ways.map { pad($0, 17) }.joined())
        for kind in kinds { print("  " + pad(kind, 11) + ways.map { pad(cells[kind]?[$0] ?? "", 17) }.joined()) }
    }

    static func write(_ args: [String]) async {
        let store = WKWebsiteDataStore(forIdentifier: Profile.a)
        var cells: [String: [String: String]] = [:]
        for kind in kinds {
            for way in sameRun {
                let path = address(kind, "now-" + way), first = Page(store)
                await first.load(path)
                let was = await seen(first)
                await wait(1200)   // long enough for "expired" to expire
                _ = await Site.hits()
                var page = first
                switch way {
                case "again": page = Page(store); await page.load(path)
                case "reload": await page.navigate { $0.reload() }
                case "wake": page = Page(store); let state = first.web.interactionState; await page.navigate { $0.interactionState = state }
                case "back": await page.load("/other"); await page.navigate { $0.goBack() }
                default:
                    await first.load("/other")
                    let state = first.web.interactionState
                    page = Page(store)
                    await page.navigate { $0.interactionState = state }
                    await page.navigate { $0.goBack() }
                }
                cells[kind, default: [:]][way] = await describe(page, path, was: was)
                first.close(); page.close()
            }
            for way in online.map({ "online " + $0 }) + offline.map({ "offline " + $0 }) {
                let page = Page(store)
                await page.load(address(kind, way))
                let was = await seen(page)
                if way.contains("back") { await page.load("/other") }
                try! (page.web.interactionState as! Data).write(to: file(kind, way))
                try! JSONEncoder().encode(was).write(to: file(kind, way + " seen"))
                page.close()
            }
        }
        table("without quitting", sameRun, cells)
        await wait(3000)
    }

    static func read(_ args: [String]) async {
        let store = WKWebsiteDataStore(forIdentifier: Profile.a), ways = args[0] == "online" ? online : offline
        var cells: [String: [String: String]] = [:]
        _ = await Site.hits()
        for kind in kinds {
            for way in ways {
                let name = args[0] + " " + way, path = address(kind, name), page = Page(store)
                let state = try! Data(contentsOf: file(kind, name)), was = try! JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file(kind, name + " seen")))
                switch way {
                case "again": await page.load(path)
                case "cache first": await page.load(path, .returnCacheDataElseLoad)
                case "cache only": await page.load(path, .returnCacheDataDontLoad)
                case "wake": await page.navigate { $0.interactionState = state }
                default:
                    await page.navigate { $0.interactionState = state }
                    await page.navigate { $0.goBack() }
                }
                cells[kind, default: [:]][way] = await describe(page, path, was: was)
                page.close()
            }
        }
        table("after quitting, site \(args[0] == "online" ? "running" : "stopped")", ways, cells)
    }

    /// Does a page with a service worker that lets requests through still use the HTTP cache?
    static func worker(_ args: [String]) async {
        let page = Page(WKWebsiteDataStore(forIdentifier: Profile.b))
        await page.load("/other")
        let get = "return await (await fetch('/data/fresh/worker')).text()"
        let before = [await page.js(get), await page.js(get)].map { "\($0 ?? "-")" }
        await page.js("await navigator.serviceWorker.register('/worker.js'); await navigator.serviceWorker.ready; while (!navigator.serviceWorker.controller) await new Promise(r => setTimeout(r, 20))")
        let after = [await page.js(get), await page.js(get)].map { "\($0 ?? "-")" }
        await page.js("for (const r of await navigator.serviceWorker.getRegistrations()) await r.unregister()")
        await page.load("/other")
        let without = [await page.js(get), await page.js(get)].map { "\($0 ?? "-")" }
        print("\ncached file, number of the answer: before a service worker \(before), with one that does nothing \(after), after removing it \(without)")
        page.close()
    }

    // MARK: How large it gets

    static func checkLimit() async {
        let site = Site()
        await site.start()
        await Profile.reset()
        let free = (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity ?? 0
        print("free disk: \(free / 1_000_000_000) GB")
        _ = await Relaunch.step("fill", "a", "40", "20", "marked")
        _ = await Relaunch.step("fill", "a", "300", "0")
        _ = await Relaunch.step("fill", "b", "40", "0")
        for id in [Profile.a, Profile.b] { print("\(id.uuidString.suffix(1)): \(size(id)) MB") }
        await site.stop()
        _ = await Relaunch.step("still-there")
        await Profile.reset()
    }
    static func size(_ id: UUID) -> Int {
        Disk.files(Disk.library.appending(path: "WebKit/\(Disk.id)/WebsiteDataStore/\(id.uuidString.lowercased())/NetworkCache")).map(\.size).reduce(0, +) / 1_000_000
    }
    /// Loads files of 5 MB each. The second number is a limit in MB set on Foundation's own cache, to see if WebKit cares.
    static func fill(_ args: [String]) async {
        let id = args[0] == "a" ? Profile.a : Profile.b, limit = Int(args[2])!
        if limit > 0 { URLCache.shared = URLCache(memoryCapacity: 1_000_000, diskCapacity: limit * 1_000_000) }
        let page = Page(WKWebsiteDataStore(forIdentifier: id))
        if args.count > 3 { for i in 0..<20 { await page.load("/page/fresh/old-\(i)") } }
        await page.load("/other")
        var sizes: [Int] = []
        for i in 0..<Int(args[1])! {
            await page.js("const r = (await fetch(`/big/\(args[0])-\(args[2])-\(i)`)).body.getReader(); while (!(await r.read()).done);")
            if i % 20 == 19 { await wait(1500); sizes.append(size(id)) }
        }
        print("profile \(args[0]), \(args[1]) files of 5.2 MB\(limit > 0 ? ", URLCache.shared limited to \(limit) MB" : ""); cache in MB after every 20: \(sizes)")
        page.close()
    }
    static func stillThere(_ args: [String]) async {
        var left = 0
        for i in 0..<20 {
            let page = Page(WKWebsiteDataStore(forIdentifier: Profile.a))
            await page.load("/page/fresh/old-\(i)", .returnCacheDataDontLoad)
            if page.failure == nil { left += 1 }
            page.close()
        }
        print("of 20 pages opened before all that, still in the cache: \(left)")
    }
}
