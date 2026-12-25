import WebKit

/// Private stores, removing profiles, and what a profile costs.
@MainActor enum Lifecycle {
    // MARK: Private

    static func checkPrivate() async {
        let site = Site()
        await site.start()
        _ = await Relaunch.step("private", quiet: true)   // makes the folders WebKit always makes
        let before = Dictionary(uniqueKeysWithValues: Disk.all().map { ($0.path, $0.size) })
        _ = await Relaunch.step("private")
        await wait(1000)
        print("after quitting, files with the mark: \(Disk.containing("mark-private"))")
        print("new or changed files: \(Disk.all().filter { before[$0.path] != $0.size }.map { "\(Disk.short($0.path)) \($0.size)" })")
    }
    static func privateStep(_ args: [String]) async {
        let page = Page(.nonPersistent())
        await page.load("/page/fresh/private")
        print("wrote: \(await page.js(Isolation.write, ["mark": "mark-private"]) ?? "-")")
        await wait(3000)
        print("while open, files with the mark: \(Disk.containing("mark-private"))")
        print("stores listed: \(await WKWebsiteDataStore.allDataStoreIdentifiers.count)")
    }

    // MARK: Removing a profile

    static func remove(_ id: UUID) async -> String {
        do { try await WKWebsiteDataStore.remove(forIdentifier: id); return "removed" } catch {
            let e = error as NSError
            return "error \(e.domain) \(e.code): \(e.localizedDescription)"
        }
    }
    static func listed() async -> [String] { await WKWebsiteDataStore.allDataStoreIdentifiers.map { String($0.uuidString.suffix(1)) }.sorted() }
    static func onDisk(_ id: UUID) -> String {
        let files = Disk.all().filter { $0.path.localizedCaseInsensitiveContains(id.uuidString) }
        let folder = Disk.library.appending(path: "WebKit/\(Disk.id)/WebsiteDataStore/\(id.uuidString.lowercased())")
        let stores = files.filter { !$0.path.contains("/WebExtensions/") }
        return "store folder \(FileManager.default.fileExists(atPath: folder.path()) ? "there" : "gone"), \(stores.count) files; extension files \(files.count - stores.count)"
    }

    static func checkTeardown() async {
        let site = Site()
        await site.start()
        _ = await Relaunch.step("teardown")
        print("\nhow long after closing its tabs a profile can be removed, ms")
        for kind in ["never loaded", "blank spare", "one page", "two sites", "service worker", "service worker, emptied first"] {
            var times: [Double] = []
            for _ in 0..<5 { if let ms = Double(await Relaunch.step("release", kind, quiet: true)) { times.append(ms) } }
            print("  \(kind): \(Stats(times))")
        }
    }
    static func release(_ args: [String]) async {
        let kind = args[0]
        await Profile.reset()
        func use() async {
            let page = Page(WKWebsiteDataStore(forIdentifier: Profile.a))
            if kind == "never loaded" { page.close(); return }
            if kind == "blank spare" { await page.navigate { $0.load(URLRequest(url: URL(string: "about:blank")!)) }; page.close(); return }
            await page.load("/other")
            if kind == "two sites" { await page.navigate { $0.load(URLRequest(url: URL(string: "http://127.0.0.1:47655/other")!)) } }
            if kind.hasPrefix("service worker") { await page.js(Isolation.write, ["mark": "mark-a"]) }
            if kind.hasSuffix("emptied first") { await page.web.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) }
            await wait(500)
            page.close()
        }
        await use()
        let start = now()
        while await remove(Profile.a) != "removed", now() - start < 30_000 { await wait(10) }
        print(now() - start)
    }
    /// Crashes on purpose, so macOS may show a crash report.
    static func checkFirstCall() async {
        for first in ["remove-first", "list-first", "touch-first"] { print("\(first):"); _ = await Relaunch.step(first) }
    }
    /// WebKit writes a page's file (OPFS) to a temporary copy first. What happens to the copy?
    static func checkLeftovers() async {
        func copies() -> [String] { Disk.all().map(\.path).filter { $0.contains("FileSystemWritableStream") } }
        let site = Site()
        await site.start()
        for path in copies() { try? FileManager.default.removeItem(atPath: path) }
        for _ in 1...3 {
            let before = copies().count
            _ = await Relaunch.step("write", "mark-left", "1000", "terminate", quiet: true)
            let written = copies().count
            await Profile.reset()
            await wait(1000)
            print("copies before \(before), after writing one file and quitting \(written), after removing the profile \(copies().count); files with the mark: \(Disk.containing("mark-left").map { URL(filePath: $0).deletingLastPathComponent().lastPathComponent })")
        }
        for path in copies() { try? FileManager.default.removeItem(atPath: path) }
    }
    static func removeFirst(_ args: [String]) async { print("  \(await remove(Profile.c))") }
    static func listFirst(_ args: [String]) async { print("  listed: \(await listed())") }
    static func touchFirst(_ args: [String]) async { _ = WKWebsiteDataStore.nonPersistent(); print("  after making a private store: \(await remove(Profile.c))") }

    static func teardown(_ args: [String]) async {
        await Profile.reset()
        print("  at the start, listed: \(await listed())")
        var store: WKWebsiteDataStore? = WKWebsiteDataStore(forIdentifier: Profile.a)
        print("  store made, nothing loaded, listed: \(await listed())")
        var page: Page? = Page(store!)
        await page!.load("/other")
        await page!.js(Isolation.write, ["mark": "mark-a"])
        // A second site in the same tab, so that WebKit keeps the first page and its process for going back.
        await page!.navigate { $0.load(URLRequest(url: URL(string: "http://127.0.0.1:47655/other")!)) }
        print("  listed: \(await listed()); \(onDisk(Profile.a))")

        print("  view open: \(await remove(Profile.a))")
        await page!.load("/other")
        print("  the data after that: \(await Isolation.marks(page!)["localStorage"] ?? "-"); \(onDisk(Profile.a))")

        page!.close()
        print("  view closed but still referenced: \(await remove(Profile.a))")
        page = nil
        let released = now()
        print("  view released: \(await remove(Profile.a))")
        store = nil
        print("  store released: \(await remove(Profile.a))")
        var tries = 0, answer = ""
        while answer != "removed", now() - released < 20_000 { tries += 1; answer = await remove(Profile.a); if answer != "removed" { await wait(50) } }
        print(String(format: "  %@ after %d more tries, %.0f ms after the view was released", answer, tries, now() - released))
        print("  listed: \(await listed()); \(onDisk(Profile.a)); files with the mark: \(Disk.containing("mark-a"))")

        // With an extension loaded.
        var host: ExtensionHost? = ExtensionHost(Profile.b)
        do { try host!.load(try await ExtensionHost.probe(), id: "probe") } catch { print("failed: \(error)") }
        page = host!.page()
        await page!.load("/other")
        _ = await Extensions.ask(page!, "set", ["mark": "mark-b"])
        page = nil
        for p in host!.pages { p.close() }
        host!.forgetPages()
        await wait(300)
        print("  tabs closed, extension still loaded: \(await remove(Profile.b))")
        let records = await host!.controller.dataRecords(ofTypes: WKWebExtensionController.allExtensionDataTypes)
        await host!.controller.removeData(ofTypes: WKWebExtensionController.allExtensionDataTypes, from: records)
        print("  extension data removed by the controller, files with the mark: \(Disk.containing("mark-b").count)")
        host!.close()
        host = nil
        let start = now()
        repeat { answer = await remove(Profile.b); if answer != "removed" { await wait(50) } } while answer != "removed" && now() - start < 20_000
        print(String(format: "  extension unloaded and controller released: %@ after %.0f ms; %@", answer, now() - start, onDisk(Profile.b)))
        try? FileManager.default.removeItem(at: Disk.extensions(Profile.b))

        // The same identifier again.
        let again = Page(WKWebsiteDataStore(forIdentifier: Profile.a))
        await again.load("/other")
        let marks = await Isolation.marks(again)
        print("  same identifier again, marks left: \(marks.filter { $0.value != "-" })")
        // Emptying instead of removing.
        await again.js(Isolation.write, ["mark": "mark-again"])
        await again.web.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        await again.load("/other")
        print("  emptied while open, marks left: \(await Isolation.marks(again).filter { $0.value != "-" }); files with the mark: \(Disk.containing("mark-again"))")
        again.close()
    }

    // MARK: Cost

    static func checkCost() async {
        let site = Site()
        await site.start()
        await Profile.reset()
        _ = await Relaunch.step("first-view", Profile.a.uuidString, quiet: true)
        var first: [String: [Double]] = [:]
        for _ in 0..<8 {
            for kind in ["existing", "new", "private"].shuffled() {
                let id = kind == "existing" ? Profile.a.uuidString : kind == "new" ? UUID().uuidString : "private"
                if let ms = Double(await Relaunch.step("first-view", id, quiet: true)) { first[kind, default: []].append(ms) }
            }
        }
        print("first page of a freshly started app, from making the store to the first response, ms")
        for (kind, values) in first.sorted(by: { $0.key < $1.key }) { print("  \(kind): \(Stats(values))") }
        _ = await Relaunch.step("views")
        for layout in ["1x0", "1x1", "2x1", "3x1", "4x1", "1x4"] { for _ in 0..<3 { _ = await Relaunch.step("spares", layout) } }
        for id in await WKWebsiteDataStore.allDataStoreIdentifiers { _ = await remove(id) }
    }
    static func firstView(_ args: [String]) async {
        let start = now()
        let page = Page(UUID(uuidString: args[0]).map { WKWebsiteDataStore(forIdentifier: $0) } ?? .nonPersistent())
        await page.load("/other")
        print(page.committed! - start)
        await wait(300)
    }

    /// The app is already running with one page open.
    static func views(_ args: [String]) async {
        let open = WKWebsiteDataStore(forIdentifier: Profile.a), base = Page(open)
        await base.load("/other")
        // Profiles that exist on disk but have not been used since the app started.
        let existing = (0..<12).map { _ in UUID() }
        if args.isEmpty {
            for id in existing { _ = await Relaunch.step("first-view", id.uuidString, quiet: true) }
        }
        var store: [String: [Double]] = [:], make: [String: [Double]] = [:], commit: [String: [Double]] = [:], spare: [String: [Double]] = [:]
        for i in 0..<12 {
            for kind in ["1 same profile", "2 existing profile", "3 new profile", "4 private"].shuffled() {
                for warm in [false, true] {
                    let id = warm ? UUID() : existing[i]
                    if warm && kind.hasPrefix("2") { continue }
                    let t0 = now()
                    let s = kind.hasPrefix("1") ? open : kind.hasPrefix("2") ? WKWebsiteDataStore(forIdentifier: id) : kind.hasPrefix("3") ? WKWebsiteDataStore(forIdentifier: UUID()) : .nonPersistent()
                    let t1 = now()
                    let page = Page(s)
                    let t2 = now()
                    if warm {
                        await page.navigate { $0.load(URLRequest(url: URL(string: "about:blank")!)) }
                        await wait(300)
                        let t = now()
                        await page.load("/other")
                        spare[kind, default: []].append(page.committed! - t)
                    } else {
                        await page.load("/other")
                        store[kind, default: []].append(t1 - t0); make[kind, default: []].append(t2 - t1); commit[kind, default: []].append(page.committed! - t2)
                    }
                    page.close()
                    await wait(200)
                }
            }
        }
        print("one more page in a running app, ms")
        for kind in commit.keys.sorted() {
            print("  \(kind)\n    store: \(Stats(store[kind]!))\n    view: \(Stats(make[kind]!))\n    load to first response: \(Stats(commit[kind]!))\n    the same with a spare: \(spare[kind].map { "\(Stats($0))" } ?? "-")")
        }
    }

    /// `2x1` is two profiles with one spare each.
    static func spares(_ args: [String]) async {
        let numbers = args[0].split(separator: "x").map { Int($0)! }
        let ids = [Profile.a, Profile.b, Profile.c, UUID()]
        var pages: [Page] = []
        for id in ids.prefix(numbers[0]) {
            let store = WKWebsiteDataStore(forIdentifier: id)
            if numbers[1] == 0 { _ = await store.httpCookieStore.allCookies() }
            for _ in 0..<numbers[1] {
                let page = Page(store, attached: false)
                await page.navigate { $0.load(URLRequest(url: URL(string: "about:blank")!)) }
                pages.append(page)
            }
        }
        await wait(5000)
        print("  \(args[0]): \(Processes.line())")
        withExtendedLifetime(pages) {}
    }
}
