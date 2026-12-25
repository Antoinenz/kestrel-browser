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
        _ = await Relaunch.step("open-pages")
        for (i, mb) in [40, 40, 80, 160, 320].enumerated() {
            _ = await Relaunch.step("fill", "a", "5120", "\(mb)", "round\(i)")
            _ = await Relaunch.step("still-there", "\(i)")
        }
        _ = await Relaunch.step("fill", "b", "100", "300", "small")
        _ = await Relaunch.step("fill", "c", "5120", "60", "limited", "20")
        _ = await Relaunch.step("fill", "default", "5120", "150", "default")
        await Profile.reset()
        _ = await Relaunch.step("fill", "a", "5120", "200", "private-setting", "0", "2")
        for id in [Profile.a, Profile.b, Profile.c] { print("\(id.uuidString.suffix(1)): \(size(id)) MB") }
        await Profile.reset()
        _ = await Relaunch.step("empty-default")
        _ = await Relaunch.step("back")
        _ = await Relaunch.step("back", "2")
    }
    static func size(_ id: UUID?) -> Int {
        let place = id.map { "WebKit/\(Disk.id)/WebsiteDataStore/\($0.uuidString.lowercased())/NetworkCache" } ?? "Caches/\(Disk.id)/WebKit/NetworkCache"
        return Disk.files(Disk.library.appending(path: place)).map(\.size).reduce(0, +) / 1_000_000
    }
    /// Five groups of 20 small pages, each group to be looked for once.
    static func openPages(_ args: [String]) async {
        let page = Page(WKWebsiteDataStore(forIdentifier: Profile.a))
        for i in 0..<100 { await page.load("/page/fresh/old-\(i)") }
        await wait(3000)
        page.close()
    }
    /// Loads files until so many MB have gone through. The last argument is a limit in MB for Foundation's own cache, to see if WebKit cares.
    static func fill(_ args: [String]) async {
        let id: UUID? = ["a": Profile.a, "b": Profile.b, "c": Profile.c][args[0]], kb = Int(args[1])!, mb = Int(args[2])!
        if args.count > 4, args[4] != "0" { URLCache.shared = URLCache(memoryCapacity: 1_000_000, diskCapacity: Int(args[4])! * 1_000_000) }
        if args.count > 5 { setModel(UInt32(args[5])!) }
        let page = Page(id.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .default())
        await page.load("/other")
        var sizes: [Int] = [], number = 0
        while number * kb < mb * 1000 {
            let count = max(1, 10_000 / kb)   // at most 10 MB, then a look at the disk
            await page.js("""
            for (let i = from; i < from + count; i++) { const r = (await fetch(`/big/${kb}/${name}-${i}`)).body.getReader(); while (!(await r.read()).done); }
            """, ["from": number, "count": count, "kb": kb, "name": args[3]])
            number += count
            await wait(1500)
            sizes.append(size(id))
        }
        print("\(args[0]), \(mb) MB in files of \(kb) KB\(args.count > 5 ? ", private cache model \(args[5])" : args.count > 4 ? ", URLCache.shared limited to \(args[4]) MB" : ""): highest \(sizes.max() ?? 0) MB; along the way: \(sizes)")
        page.close()
    }
    /// Not public. 1 is an app that shows documents, which is what every app gets, 2 is a web browser.
    static func setModel(_ model: UInt32) {
        typealias Set = @convention(c) (UnsafeRawPointer, UInt32) -> Void
        guard let set = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "WKContextSetCacheModel") else { return print("no way to set the cache model") }
        unsafeBitCast(set, to: Set.self)(Unmanaged.passUnretained(WKWebViewConfiguration().processPool).toOpaque(), model)
    }
    /// How many pages WebKit keeps alive in memory for going back.
    static func back(_ args: [String]) async {
        if let model = args.first { setModel(UInt32(model)!) }
        let page = Page(.nonPersistent())
        for i in 0..<10 {
            await page.load("/page/fresh/back-\(i)")
            await page.js("window.alive = true")
        }
        var alive: [String] = []
        for _ in 0..<9 { await page.navigate { $0.goBack() }; alive.append(await page.js("return window.alive ? 'alive' : 'loaded again'") as? String ?? "-") }
        print("going back 9 times\(args.isEmpty ? "" : ", private cache model \(args[0])"): \(alive)")
        page.close()
    }
    static func stillThere(_ args: [String]) async {
        var left = 0
        let group = Int(args[0])!
        for i in 0..<20 {
            let page = Page(WKWebsiteDataStore(forIdentifier: Profile.a))
            await page.load("/page/fresh/old-\(group * 20 + i)", .returnCacheDataDontLoad)
            if page.failure == nil { left += 1 }
            page.close()
        }
        print("  of 20 pages opened before that, still in the cache: \(left)")
    }
    static func emptyDefault(_ args: [String]) async {
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        await wait(1000)
        print("default store emptied, cache: \(size(nil)) MB")
    }
}
