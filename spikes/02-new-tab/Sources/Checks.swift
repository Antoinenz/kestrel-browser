import AppKit
import Network
import WebKit

struct Stats: CustomStringConvertible {
    let sorted: [Double]
    init(_ values: [Double]) { sorted = values.sorted() }
    func at(_ q: Double) -> Double { sorted.isEmpty ? .nan : sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] }
    var description: String { String(format: "median %.2f, p95 %.2f, max %.2f (n=%d)", at(0.5), at(0.95), sorted.last ?? .nan, sorted.count) }
}

/// A page server inside the app, so results do not depend on the internet.
final class PageServer {
    private let listener = try! NWListener(using: .tcp, on: .any)
    let html: String
    init(html: String) { self.html = html }
    func start() async -> URL {
        listener.newConnectionHandler = { [html] c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let body = Data(html.utf8)
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
            }
        }
        await withCheckedContinuation { done in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume() } }
            listener.start(queue: .global())
        }
        return URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")!
    }
}

@MainActor final class Checks: NSObject, WKScriptMessageHandler {
    let browser: BrowserWindow
    private var painted: (() -> Void)?
    init(browser: BrowserWindow) { self.browser = browser }

    func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    // MARK: Rust core through the bridge

    func bridge() {
        let sites = ["github.com", "news.example.co.nz", "docs.example.org", "shop.example.com", "wiki.example.net"]
        for i in 0..<50_000 { core.recordVisit(url: "https://\(sites[i % 5])/page/\(i)", title: "Example page number \(i) about topic \(i % 997)") }
        print("history: 50,000 pages")
        func time(_ name: String, _ n: Int, _ work: (Int) -> Void) {
            let costs = (0..<n).map { i in let t = CACurrentMediaTime(); work(i); return (CACurrentMediaTime() - t) * 1e6 }
            print("\(name): \(Stats(costs)) µs")
        }
        time("empty call across the bridge", 5000) { _ in _ = core.resolve(text: "") }
        time("address or search?", 5000) { i in _ = core.resolve(text: i % 2 == 0 ? "news.example.co.nz/x" : "red kite") }
        for text in ["g", "gith", "example", "topic 42", "zzzz"] { time("suggest \"\(text)\"", 200) { _ in _ = core.suggest(text: text, limit: 4) } }
    }

    // MARK: New tab, then type at once

    private func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSApp.postEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: browser.window.windowNumber, context: nil, characters: characters,
                                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!, atStart: false)
        }
    }

    /// This check needs the keyboard, so it gives up as soon as somebody uses the Mac.
    private func stopIfInUse() {
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        if idle < 3 { print("stopped: the Mac is in use"); exit(3) }
    }

    func typing() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let server = PageServer(html: """
        <title>Page</title><input id=i autofocus><script>
        window.keys = ''; addEventListener('keydown', e => { if (e.key.length === 1 && !e.metaKey) keys += e.key });
        window.block = ms => setTimeout(() => { const end = Date.now() + ms; while (Date.now() < end); }, 0);
        </script>
        """)
        let url = await server.start()
        browser.omnibox.suggestsFromWeb = false
        for i in 0..<5000 { core.recordVisit(url: "https://kestrel.example/page/\(i)", title: "Kestrel page \(i)") }
        browser.go(to: url)
        let page = browser.selected!
        await wait(1500)
        let word: [(String, UInt16)] = [("k", 40), ("e", 14), ("s", 1), ("t", 17), ("r", 15), ("e", 14), ("l", 37)]

        // Keys that arrive together show who gets them; 60 ms apart is fast typing.
        for (blocked, gap) in [(false, 0), (false, 60), (true, 0), (true, 60)] {
            for first in [false, true] {
                BrowserApplication.browserKeysFirst = first
                let tries = blocked ? 10 : 20
                var delays: [Double] = [], exact = 0, leaked = 0
                for _ in 0..<tries {
                    stopIfInUse()
                    guard NSApp.isActive, browser.window.isKeyWindow else { print("stopped: lost the keyboard"); exit(3) }
                    browser.select(page)
                    _ = try? await page.webView!.evaluateJavaScript("keys = ''; document.getElementById('i').focus(); \(blocked ? "block(600)" : "0"); true")
                    await wait(blocked ? 40 : 30)
                    var ready: Double?
                    let start = CACurrentMediaTime()
                    browser.newTabReady = { ready = ($0 - start) * 1000 }
                    key("t", 17, .command)
                    for (c, code) in word {
                        if gap > 0 { await wait(gap) }
                        key(c, code)
                    }
                    let limit = CACurrentMediaTime() + (blocked ? 1 : 0.4)
                    while browser.omnibox.field.stringValue != "kestrel", CACurrentMediaTime() < limit { await wait(4) }
                    if blocked { await wait(700) }
                    if let ready { delays.append(ready) }
                    if ready != nil, browser.omnibox.field.stringValue == "kestrel" { exact += 1 }
                    let got = try? await page.webView!.evaluateJavaScript("keys") as? String
                    if got?.isEmpty == false { leaked += 1 }
                    for tab in browser.tabs where tab !== page { browser.close(tab) }
                }
                print("\(blocked ? "page busy for 600 ms" : "page idle"), keys \(gap == 0 ? "at once" : "\(gap) ms apart"), \(first ? "browser first" : "system default"): "
                    + "\(exact)/\(tries) typed in full, \(leaked) leaked into the old page")
                print("  Cmd+T to address field ready: \(Stats(delays)) ms")
            }
        }
        print("local results per keystroke with 5,000 pages: \(Stats(browser.omnibox.keystrokeCosts)) µs")
    }

    // MARK: Is a spare web view worth it?

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) { painted?() }

    private func pid(_ view: WKWebView) -> pid_t { (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0 }

    private func footprint(_ pid: pid_t) -> Double? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : nil
    }

    func webViews() async {
        let server = PageServer(html: """
        <title>Page</title><h1>Hello</h1><script>
        requestAnimationFrame(() => requestAnimationFrame(() => webkit.messageHandlers.painted.postMessage(1)))
        </script>
        """ + String(repeating: "<p>Some text on the page.</p>", count: 200))
        let url = await server.start()
        await wait(1000)
        let host = browser.window.contentView!.subviews[2]

        func make() -> WKWebView { let v = browser.makeWebView(); v.configuration.userContentController.add(self, name: "painted"); return v }
        enum Way: String, CaseIterable { case fresh = "made when needed", spare = "spare, never loaded", warm = "spare, blank page loaded", restore = "made when needed, session restored" }
        var create: [Way: [Double]] = [:], commit: [Way: [Double]] = [:], paint: [Way: [Double]] = [:], memory: [Way: [Double]] = [:]
        var session: Any?

        setvbuf(stdout, nil, _IOLBF, 0)
        let rounds = CommandLine.arguments.last.flatMap(Int.init) ?? 20
        for round in 0...rounds {
            for way in Way.allCases.shuffled() {
                if way == .restore, session == nil { continue }
                var spare: WKWebView?
                if way == .spare || way == .warm {
                    spare = make()
                    if way == .warm { spare!.loadHTMLString("", baseURL: nil) }
                    await wait(1500)
                    let id = pid(spare!)
                    if id > 0, let mb = footprint(id) { memory[way, default: []].append(mb) }
                } else { await wait(300) }

                let start = CACurrentMediaTime()
                func elapsed() -> Double { (CACurrentMediaTime() - start) * 1000 }
                let view = spare ?? make()
                let made = elapsed()
                view.frame = host.bounds
                host.addSubview(view)
                let tab = Tab(browser: browser)
                tab.attach(view)
                var committed: Double?, shown: Double?
                tab.onCommit = { committed = elapsed() }
                painted = { shown = elapsed() }
                if way == .restore { view.interactionState = session } else { view.load(URLRequest(url: url)) }
                // A covered window never paints, so then only the first response counts.
                func done() -> Bool { committed != nil && (shown != nil || !browser.window.occlusionState.contains(.visible)) }
                while !done(), elapsed() < 8000 { await wait(1) }
                if round == 0 { print("warm-up, \(way.rawValue): response \(committed.map { "\(Int($0)) ms" } ?? "none"), painted \(shown.map { "\(Int($0)) ms" } ?? "never"), window visible \(browser.window.occlusionState.contains(.visible))") }
                if round > 0 {
                    create[way, default: []].append(made)
                    if let committed { commit[way, default: []].append(committed) }
                    if let shown { paint[way, default: []].append(shown) }
                }
                session = session ?? view.interactionState
                view.configuration.userContentController.removeAllScriptMessageHandlers()
                view.removeFromSuperview()
            }
        }
        print("window visible: \(browser.window.occlusionState.contains(.visible))")
        for way in Way.allCases {
            print(way.rawValue)
            print("  creating the view:  \(Stats(create[way] ?? [])) ms")
            print("  first response:     \(Stats(commit[way] ?? [])) ms")
            print("  painted:            \(Stats(paint[way] ?? [])) ms")
            print("  memory while spare: \(memory[way].map { "\(Stats($0)) MB" } ?? "no web process")")
        }
    }
}
