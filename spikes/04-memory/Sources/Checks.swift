import AppKit
import WebKit

@MainActor final class Checks {
    let browser: BrowserWindow
    private let sleeper: Sleeper
    init(browser: BrowserWindow) {
        self.browser = browser
        sleeper = Sleeper(browser: browser)
        browser.configure = { $0.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
    }
    func run(_ name: String) async {
        await wait(1200)
        switch name {
        case "--check-crash": await crash()
        case "--check-protect": await protect()
        case "--check-spare": await spare()
        case "--check-policy": await policy()
        case "--check-background": await background()
        default: print("unknown check")
        }
    }

    func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func now() -> Double { CACurrentMediaTime() * 1000 }
    func js(_ tab: Tab, _ script: String, world: WKContentWorld? = nil) async -> Any? { try? await tab.webView?.callAsyncJavaScript(script, contentWorld: world ?? .page) }
    func until(_ seconds: Double, _ test: () -> Bool) async -> Double? {
        let start = now()
        while !test() { if now() - start > seconds * 1000 { return nil }; await wait(5) }
        return now() - start
    }
    func ms(_ t: Double?) -> String { t.map { "\(Int($0)) ms" } ?? "never" }

    func open(_ url: URL, settle: Int = 800) async -> Tab {
        browser.newTab(nil)
        browser.go(to: url)
        let tab = browser.selected!
        await wait(100)
        _ = await until(20) { tab.webView?.isLoading != true }
        await wait(settle)
        return tab
    }
    /// Leaves for an empty tab and waits until everything about the old one is noted.
    func leave() async { browser.newTab(nil); await wait(700) }

    /// Process 0 would mean this app and everything started with it.
    func endProcess(of tab: Tab) {
        if tab.process > 1 { kill(tab.process, SIGKILL) } else { print("  no process to end") }
    }

    // MARK: A spare web view that is needed again at once

    func spare() async {
        let site = await PageServer().start()
        let page = site.appending(path: "article")
        for delay in [0, 5, 20, 60, 300] {
            var (restored, loaded, times) = (0, 0, [Double]())
            for _ in 0..<10 {
                let tab = await open(page, settle: 200)
                await leave()
                await browser.sleep([tab])
                browser.dropSpare()
                browser.makeSpare()
                await wait(delay)
                let start = now()
                browser.select(tab)
                _ = await until(9) { tab.isReady }
                times.append(now() - start)
                await wait(200)
                if tab.webView?.url == page { restored += 1 }
                browser.close(tab)

                browser.newTab(nil)
                browser.dropSpare()
                browser.makeSpare()
                await wait(delay)
                browser.go(to: page)
                await wait(500)
                if browser.selected?.webView?.url == page { loaded += 1 }
                browser.close(browser.selected!)
            }
            print("  taken after \(delay) ms: woke with the right page \(restored) of 10, live after \(Int(times.sorted()[5])) ms; opened the right page \(loaded) of 10")
        }
    }

    // MARK: A page's process dies

    func crash() async {
        let site = await PageServer().start()
        let fill = "document.getElementById('name').value = 'Red kite'; scrollTo(0, 3000)"
        let look = "return Math.round(scrollY) + ', ' + document.getElementById('name').value"

        print("WebKit alone, no handler:")
        for hidden in [true, false] {
            let tab = await open(site.appending(path: "article"))
            tab.webView!.navigationDelegate = nil
            _ = await js(tab, fill)
            await wait(300)
            if hidden { await leave() }
            let pid = tab.process
            endProcess(of: tab)
            await wait(2000)
            let before = tab.process
            if hidden { browser.select(tab) }
            await wait(2500)
            let image = await Picture.take(of: tab.webView!)
            print("  \(hidden ? "hidden" : "visible"): process \(pid) -> \(before) after 2 s -> \(tab.process) when shown; "
                + "blank: \(image.map { Picture.variation(Picture.thumb($0)) < 3 } ?? true); \(await js(tab, look) ?? "no answer")")
            browser.close(tab)
        }

        print("our handling:")
        let tab = await open(site.appending(path: "article"))
        _ = await js(tab, fill)
        await wait(300)
        await leave()
        endProcess(of: tab)
        let slept = await until(3) { tab.isAsleep }
        print("  hidden: asleep after \(ms(slept)), picture kept: \(tab.picture != nil)")
        browser.select(tab)
        let live = await until(9) { tab.isReady }
        await wait(300)
        print("  shown: live after \(ms(live)); \(await js(tab, look) ?? "no answer")")

        // Typed since the page was last shown, so WebKit has had no reason to save it.
        _ = await js(tab, "document.getElementById('name').value = 'Blue kite'; scrollTo(0, 2000)")
        await wait(1500)
        endProcess(of: tab)
        _ = await until(3) { !tab.isReady }
        let again = await until(9) { tab.isReady }
        await wait(300)
        print("  visible, first time: live after \(ms(again)); \(await js(tab, look) ?? "no answer")")
        endProcess(of: tab)
        await wait(800)
        print("  visible, second time within 30 s: broken page shown: \(tab.isBroken), web view gone: \(tab.webView == nil)")
        browser.reloadPage(nil)
        let retried = await until(9) { tab.isReady }
        await wait(300)
        print("  loaded again by hand: live after \(ms(retried)); \(await js(tab, look) ?? "no answer")")
    }

    // MARK: What keeps a tab awake

    func protect() async {
        let site = await PageServer().start()
        func type(_ target: String) -> String { "const e = \(target); e.focus(); e.ownerDocument.execCommand('insertText', false, 'Half a message')" }
        let cases: [(String, String, String, String)] = [
            ("nothing special", "article", "", "none"),
            ("text in a field", "typing", type("document.getElementById('field')"), "typed text"),
            ("text in an editable box", "typing", type("document.getElementById('box')"), "typed text"),
            ("text in a frame", "typing", type("document.getElementById('frame').contentDocument.getElementById('field')"), "typed text"),
            ("text typed and sent", "typing", type("document.getElementById('box')") + "; e.textContent = ''", "none"),
            ("text set by the page itself", "typing", "document.getElementById('field').value = 'x'", "none"),
            ("sound playing", "sound", "await document.getElementById('sound').play()", "playing"),
            ("sound paused", "sound", "const s = document.getElementById('sound'); await s.play(); s.pause()", "none"),
            ("sound that wants to start by itself", "loud", "", "none"),
            ("muted video", "drawn", "", "none"),
            ("PDF", "file.pdf", "", "PDF"),
            ("still loading", "endless", "", "loading"),
        ]
        for (name, page, script, expected) in cases {
            browser.newTab(nil)
            browser.go(to: site.appending(path: page))
            let tab = browser.selected!
            await wait(1500)
            if !script.isEmpty { do { _ = try await tab.webView!.callAsyncJavaScript(script, contentWorld: .page) } catch { print("  script failed: \(error.localizedDescription)") } }
            await wait(300)
            await leave()
            await wait(1000)
            let start = now()
            let reason = await tab.protection() ?? "none"
            print("  \(reason == expected ? "ok  " : "FAIL") \(name): \(reason)\(reason == expected ? "" : ", expected \(expected)") (\(ms(now() - start)))")
            if CommandLine.arguments.contains("--details"), let view = tab.webView, page == "sound" || page == "drawn" {
                let element = await js(tab, "const m = document.querySelector('audio,video'); return `paused ${m.paused}, muted ${m.muted}, at ${m.currentTime}`") ?? ""
                let known = ["_isPlayingAudio", "_isPictureInPictureActive", "_hasActiveVideoForControlsManager"].filter { view.responds(to: Selector($0)) }
                print("       public state \(await view.requestMediaPlaybackState().rawValue); \(known.map { "\($0) \(view.value(forKey: $0) ?? "-")" }.joined(separator: ", ")); \(element)")
            }
            browser.close(tab)
        }

        // Without the rule against it, the same page must start playing, or the test above says nothing.
        browser.startsSilent = false
        browser.dropSpare()
        let loud = await open(site.appending(path: "loud"))
        print("  control, allowed to start by itself: \(loud.webView?.value(forKey: "_isPlayingAudio") as? Bool == true ? "plays" : "silent")")
        browser.startsSilent = true
        browser.dropSpare()

        let tab = await open(site.appending(path: "sound"))
        _ = await js(tab, "const s = document.getElementById('sound'); await s.play(); s.pause(); s.currentTime = 12")
        await wait(500)
        await leave()
        await browser.sleep([tab])
        browser.select(tab)
        _ = await until(9) { tab.isReady }
        await wait(1500)
        print("  a recording paused at 12 s, after waking: \(await js(tab, "const s = document.getElementById('sound'); return `${s.currentTime.toFixed(1)} s, paused ${s.paused}`") ?? "no answer")")
    }

    // MARK: Order and effect

    func policy() async {
        let site = await PageServer().start()
        var tabs: [String: Tab] = [:]
        for (name, page) in [("small, old", "other"), ("large", "heavy"), ("typed in", "typing"), ("recent", "article")] {
            let tab = await open(site.appending(path: page))
            if name == "typed in" { _ = await js(tab, "const e = document.getElementById('box'); e.focus(); document.execCommand('insertText', false, 'Half a message')") }
            tabs[name] = tab
        }
        await leave()
        let ages = ["small, old": 1500.0, "large": 1200, "typed in": 9000, "recent": 60]
        for (name, tab) in tabs { tab.lastSeen = CACurrentMediaTime() - ages[name]! }
        for (name, tab) in tabs.sorted(by: { $0.key < $1.key }) { print("  \(name): \(tab.megabytes) MB, left \(Int(ages[name]!)) s ago") }
        var order: [String] = []
        sleeper.onSleep = { tab, freed in order.append("\(tabs.first { $0.value === tab }!.key) (\(freed) MB)") }
        for (name, level) in [("normal", Pressure.normal), ("warning", .warning), ("critical", .critical)] {
            order = []
            let start = now()
            while await sleeper.step(level) {}
            print("  \(name): put to sleep: \(order.isEmpty ? "nothing" : order.joined(separator: ", then ")), \(ms(now() - start))")
        }
        print("  the Mac says: \(Sleeper.pressure)")
        let pids = tabs.values.map(\.process)
        await wait(3000)
        print("  still awake: \(tabs.filter { $0.value.webView != nil }.keys.sorted()), processes left: \(pids.filter { $0 > 0 }.count)")
    }

    // MARK: Real sites, left alone for a while

    func background() async {
        let minutes = CommandLine.arguments.last.flatMap(Double.init) ?? 1
        var tabs: [Tab] = []
        for address in ["https://en.wikipedia.org/wiki/Kestrel", "https://github.com/imputnet/helium", "https://www.bbc.com/news",
                        "https://www.youtube.com/@NASA/videos", "https://www.theguardian.com/international"] {
            let tab = await open(URL(string: address)!, settle: 3500)
            _ = await js(tab, "globalThis.kestrelMark = 7; scrollTo(0, 1200)")
            await wait(700)
            tabs.append(tab)
        }
        await leave()
        let area = browser.area.convert(browser.area.bounds, to: nil)
        let recorder = Recorder(crop: CGRect(x: area.minX + 2, y: browser.window.frame.height - area.maxY + 2, width: area.width - 4, height: area.height - 4))
        try? await recorder.start(browser.window)
        func sizes() -> String { tabs.map { "\($0.webView == nil ? "asleep" : "\($0.megabytes) MB")" }.joined(separator: ", ") }
        print("sites: \(tabs.map { $0.url?.host() ?? "?" }.joined(separator: ", "))")
        print("just left: \(sizes())")
        let pids = tabs.map(\.process)
        let end = now() + minutes * 60_000
        while now() < end { await wait(Int(min(60_000, max(1, end - now())))); print("  \(sizes()); pressure \(Sleeper.pressure)") }
        for (tab, pid) in zip(tabs, pids) {
            let died = tab.process != pid
            let packed = tab.picture?.isPacked ?? false
            _ = recorder.take()
            let start = now()
            browser.select(tab)
            let ready = await until(9) { tab.isReady }
            let mark = await js(tab, "return globalThis.kestrelMark ?? 0")
            let answer = now() - start
            await wait(900)
            let frames = recorder.take().filter { $0.time * 1000 >= start }
            // The empty tab from before is on the screen until the first new frame, and is blank itself.
            let new = frames.drop { Picture.variation($0.look) < 3 }
            let blank = new.filter { Picture.variation($0.look) < 3 }.count
            let first = new.first.map { $0.time * 1000 - start }
            print("\(tab.url?.host() ?? "?"): process \(died ? "gone" : "kept"), picture packed \(packed), sent in \(ms(browser.pictureCost)), live after \(ms(ready)), "
                + "page answers after \(ms(answer)), script value \(mark ?? "none"), something to see after \(ms(first)), \(new.count) frames, \(blank) blank")
            await leave()
        }
        await recorder.stop()

        print("sleeping frees:")
        for tab in tabs {
            let (size, pid) = (tab.megabytes, tab.process)
            await browser.sleep([tab])
            let gone = await until(30) { pid < 2 || kill(pid, 0) != 0 }
            print("  \(tab.url?.host() ?? "?"): \(size) MB, process gone after \(ms(gone)); keeps \((tab.picture?.bytes ?? 0) / 1024) KB of picture and \(((tab.saved?.session as? Data)?.count ?? 0) / 1024) KB of state")
        }
    }
}
