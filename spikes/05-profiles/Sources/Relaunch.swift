import WebKit

/// What is still there after quitting. The site keeps running in the parent, each step is an app of its own.
@MainActor enum Persistence {
    static let folder = URL.temporaryDirectory.appending(path: Disk.id + "-steps")

    static func check() async {
        let site = Site()
        await site.start()
        defer { try? FileManager.default.removeItem(at: folder) }
        for ending in ["exit", "terminate", "kill"] {
            for delay in ["0", "1000", "5000"] {
                var rows: [(String, [String: String])] = []
                for run in 1...3 {
                    let mark = "\(ending)-\(delay)-\(run)"
                    let wrote = await Relaunch.step("write", mark, delay, ending, quiet: true)
                    if wrote != "ok" { print("  writing: \(wrote)") }
                    let back = await Relaunch.step("read", quiet: true)
                    let seen = (try? JSONDecoder().decode([String: String].self, from: Data(back.utf8))) ?? ["js_lasting": back]
                    rows.append(("run \(run)", seen.mapValues { $0 == mark ? "yes" : $0 }))
                }
                print("\n\(ending) \(delay) ms after writing. Still there?")
                Isolation.table(rows)
            }
        }
        print("\nsession cookies put back by the app, and the tab's session restored:")
        _ = await Relaunch.step("write", "kept", "1000", "exit", quiet: true)
        let back = await Relaunch.step("read", "with-session", quiet: true)
        var seen = (try? JSONDecoder().decode([String: String].self, from: Data(back.utf8))) ?? ["js_lasting": back]
        let attributes = seen.removeValue(forKey: "attributes")
        Isolation.table([("", seen)])
        print("  \(attributes ?? "")")
    }

    static func write(_ args: [String]) async {
        await Profile.reset()
        let store = WKWebsiteDataStore(forIdentifier: Profile.a), page = Page(store)
        await page.load("/other")
        let result = await page.js(Isolation.write, ["mark": args[0]])
        print(result ?? "nothing")
        if args[1] != "0" {
            let cookies = await store.httpCookieStore.allCookies().compactMap(\.properties)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? NSKeyedArchiver.archivedData(withRootObject: cookies, requiringSecureCoding: false).write(to: folder.appending(path: "cookies"))
            try? (page.web.interactionState as? Data)?.write(to: folder.appending(path: "session"))
        }
        await wait(Int(args[1])!)
        switch args[2] {
        case "terminate": NSApp.terminate(nil)
        case "kill": kill(getpid(), SIGKILL)
        default: exit(0)
        }
    }

    static func read(_ args: [String]) async {
        let store = WKWebsiteDataStore(forIdentifier: Profile.a), page = Page(store)
        if args.first == "with-session" {
            let saved = try! NSKeyedUnarchiver.unarchivedObject(ofClasses: [NSArray.self, NSDictionary.self, NSString.self, NSDate.self, NSNumber.self, NSURL.self],
                                                                 from: Data(contentsOf: folder.appending(path: "cookies"))) as! [[HTTPCookiePropertyKey: Any]]
            for cookie in saved.compactMap(HTTPCookie.init) where cookie.isSessionOnly { await store.httpCookieStore.setCookie(cookie) }
            let state = try! Data(contentsOf: folder.appending(path: "session"))
            await page.navigate { $0.interactionState = state }
        } else {
            await page.load("/other")
        }
        var seen = await Isolation.marks(page)
        if args.first == "with-session" {
            for c in await store.httpCookieStore.allCookies() { seen["attributes"] = (seen["attributes"] ?? "") + "\(c.name) httpOnly=\(c.isHTTPOnly) session=\(c.isSessionOnly); " }
        }
        print(String(decoding: try! JSONEncoder().encode(seen), as: UTF8.self))
    }
}
