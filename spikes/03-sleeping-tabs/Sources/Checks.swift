import AppKit
import UniformTypeIdentifiers
import WebKit

struct Stats: CustomStringConvertible {
    let sorted: [Double]
    init(_ values: [Double]) { sorted = values.sorted() }
    func at(_ q: Double) -> Double { sorted.isEmpty ? .nan : sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] }
    var description: String { String(format: "median %.1f, max %.1f (n=%d)", at(0.5), sorted.last ?? .nan, sorted.count) }
}

@MainActor final class Checks {
    let browser: BrowserWindow
    init(browser: BrowserWindow) {
        self.browser = browser
        // Lets WebKit paint while other windows cover this one. Only for checks.
        browser.configure = { $0.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
    }

    func run(_ name: String) async {
        switch name {
        case "--check-state": await state()
        case "--check-wake": await wake()
        case "--check-newtab": await newTab()
        case "--check-keys": await keys()
        case "--check-sites": await sites()
        case "--check-look": await look()
        case "--check-bangs": await bangs()
        default: print("unknown check")
        }
    }

    func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func now() -> Double { CACurrentMediaTime() * 1000 }
    func js(_ tab: Tab, _ script: String) async -> Any? { try? await tab.webView?.callAsyncJavaScript(script, contentWorld: .page) }

    func open(_ url: URL) async -> Tab {
        browser.newTab(nil)
        browser.go(to: url)
        let tab = browser.selected!
        await wait(100)
        while tab.webView?.isLoading == true { await wait(20) }
        await wait(800)
        return tab
    }

    // MARK: What a page keeps, and what a picture costs

    func state() async {
        let site = await PageServer().start()
        await wait(800)
        for page in ["article", "heavy", "app", "drawn"] {
            let tab = await open(site.appending(path: page))
            let view = tab.webView!
            _ = await js(tab, """
            window.count = 7;
            const n = document.getElementById('name'); if (n) { n.value = 'Red kite'; document.getElementById('note').value = 'Some notes' }
            (document.getElementById('s') ?? document.scrollingElement).scrollTo(0, \(page == "drawn" ? 0 : 3000))
            """)
            await wait(300)
            print("\n\(page), \(Int(view.bounds.width)) x \(Int(view.bounds.height)) points")

            var costs: [Double] = [], small: [Double] = []
            var seen: CGImage?
            for _ in 0..<10 { let t = now(); seen = await Picture.take(of: view); costs.append(now() - t) }
            for _ in 0..<10 { let t = now(); _ = await Picture.take(of: view, width: 160); small.append(now() - t) }
            guard let seen else { print("no picture"); continue }
            let look = Picture.thumb(seen)
            print("  picture \(seen.width) x \(seen.height): \(Stats(costs)) ms; 160 wide: \(Stats(small)) ms; variation \(Int(Picture.variation(look)))")
            var compare: [Double] = []
            for _ in 0..<10 { let t = now(); _ = Picture.difference(look, Picture.thumb(seen)); compare.append(now() - t) }
            print("  shrinking and comparing: \(Stats(compare)) ms")
            for (name, type, quality) in [("JPEG", UTType.jpeg, 0.8), ("HEIC", .heic, 0.7)] {
                await Task.detached {
                    let t = CACurrentMediaTime()
                    guard let data = Picture.pack(seen, as: type, quality: quality) else { return }
                    let packed = CACurrentMediaTime()
                    _ = Picture.unpack(data)
                    print(String(format: "  %@: %d KB, pack %.0f ms, unpack %.0f ms", name, data.count / 1024, (packed - t) * 1000, (CACurrentMediaTime() - packed) * 1000))
                }.value
            }
            if page == "drawn" { save(seen, "drawn") }

            // The comparison must be able to say no.
            for distance in [4, 40, 400] {
                _ = await js(tab, "(document.getElementById('s') ?? document.scrollingElement).scrollBy(0, \(distance))")
                await wait(100)
                if let moved = await Picture.take(of: view, width: 160) {
                    print(String(format: "  scrolled by %d: differs by %.1f", distance, Picture.difference(look, Picture.thumb(moved))))
                }
                _ = await js(tab, "(document.getElementById('s') ?? document.scrollingElement).scrollBy(0, -\(distance))")
            }
            await wait(100)

            // Can the picture be taken after the page has left the window?
            func compareNow(_ name: String) async {
                let t = now()
                let image = await Picture.take(of: view)
                print("  \(name): " + (image.map { String(format: "%.0f ms, differs by %.1f", now() - t, Picture.difference(look, Picture.thumb($0))) } ?? "no picture"))
            }
            browser.area.hideBehind(view)
            await compareNow("picture while in the window")
            view.removeFromSuperview()
            await compareNow("just after leaving the window")
            await wait(3000)
            await compareNow("3 s after leaving the window")

            let blob = view.interactionState as? Data
            print("  session: \(blob.map { "\($0.count) bytes" } ?? "not data")")
            browser.newTab(nil)
            await wait(300)
            tab.picture = await Picture.prepare(seen)
            tab.sleep()
            print("  asleep: \(tab.isAsleep), place kept: \(tab.saved.map { "\($0.place?.y ?? 0), inner \($0.place?.inner ?? 0)" } ?? "none")")
            await wait(600)
            browser.select(tab)
            let t = now()
            while tab.webView?.isLoading != false || tab.webView?.url == nil, now() - t < 8000 { await wait(5) }
            let loaded = now() - t
            while !tab.isReady, now() - t < 9000 { await wait(5) }
            print(String(format: "  woke: loaded after %.0f ms, picture gone after %.0f ms", loaded, now() - t))
            let after = await js(tab, """
            const n = document.getElementById('name');
            return [scrollY, document.getElementById('s')?.scrollTop ?? -1, n ? n.value + '|' + document.getElementById('note').value : '-', String(window.count)].join(', ')
            """)
            print("  after waking: page scroll, inner scroll, form, script value = \(after ?? "nothing"); pages to go back to: \(tab.webView?.backForwardList.backList.count ?? -1)")
        }
    }

    private func save(_ image: CGImage, _ name: String) {
        guard let folder = CommandLine.arguments.last, folder.hasPrefix("/") else { return }
        try? Picture.pack(image, as: .png, quality: 1)?.write(to: URL(filePath: folder).appending(path: name + ".png"))
    }

    // MARK: Real sites, over the internet

    func sites() async {
        await wait(800)
        for address in ["https://en.wikipedia.org/wiki/Kestrel", "https://duckduckgo.com/?q=kestrel+bird", "https://github.com/imputnet/helium",
                        "https://www.bbc.com/news", "https://developer.mozilla.org/en-US/docs/Web/API/Window", "https://www.youtube.com/@NASA/videos"] {
            let tab = await open(URL(string: address)!)
            await wait(2500)
            _ = await js(tab, "scrollTo(0, 1200)")
            await wait(1200)
            let from = await js(tab, "return scrollY") as? Double ?? -1
            browser.newTab(nil)
            while tab.picture == nil { await wait(10) }
            await wait(500)
            await browser.sleep([tab])
            while !tab.isAsleep { await wait(5) }
            await wait(1500)
            let size = (tab.saved?.session as? Data)?.count ?? 0
            let start = now()
            browser.select(tab)
            while !tab.isReady { await wait(5) }
            let ready = now() - start
            let off = tab.picture!.lastDifference
            let loading = tab.webView!.isLoading
            await wait(1500)
            let to = await js(tab, "return scrollY") as? Double ?? -1
            print(String(format: "%@: live after %.0f ms, differs from its picture by %.1f, %@ loading; scroll %.0f -> %.0f; session %d KB",
                         tab.webView!.url!.host()!, ready, off, loading ? "still" : "done", from, to, size / 1024))
        }
    }

    // MARK: Every frame of a switch

    func wake() async {
        let site = await PageServer().start()
        await wait(800)
        let area = browser.area.convert(browser.area.bounds, to: nil)
        let height = browser.window.frame.height
        let recorder = Recorder(crop: CGRect(x: area.minX + 2, y: height - area.maxY + 2, width: area.width - 4, height: area.height - 4))
        do { try await recorder.start(browser.window) } catch { print("cannot film the window: \(error)"); return }
        let other = await open(site.appending(path: "other"))
        await wait(500)
        guard let green = recorder.take().last?.look else { print("stopped: no frames, the display is off"); exit(3) }

        enum Way: String, CaseIterable { case live = "awake tab", cold = "asleep, no spare", spare = "asleep, spare", hover = "asleep, 300 ms on the tab first" }
        for page in ["article", "heavy", "app"] where CommandLine.arguments.count < 3 || CommandLine.arguments.contains(page) {
            let tab = await open(site.appending(path: page))
            _ = await js(tab, "(document.getElementById('s') ?? document.scrollingElement).scrollTo(0, 3000)")
            await wait(400)
            print("\n\(page)")
            // How the camera sees the page is the standard, not the picture, which has twice the detail.
            let seen = recorder.take().last?.look
            for way in Way.allCases {
                var shown: [Double] = [], ready: [Double] = [], busy: [Double] = [], cost: [Double] = [], blank = 0, wrong = 0, total = 0, worst = 0.0
                for round in 0..<8 {
                    browser.select(other)
                    await wait(way == .live && round % 2 == 1 ? 6000 : 500)
                    guard tab.picture != nil, let target = seen else { print("no picture, or the display is off"); break }
                    browser.keepsSpare = way != .cold
                    if way != .live {
                        await browser.sleep([tab])
                        while !tab.isAsleep { await wait(5) }
                        await wait(1200)
                    }
                    if way == .hover { browser.prepare(tab); await wait(300) }
                    _ = recorder.take()
                    let start = now()
                    var done: Double?
                    if tab.isReady { done = 0 } else { tab.onReady = { [self] in done = done ?? now() - start } }
                    browser.select(tab)
                    busy.append(now() - start)
                    cost.append(browser.pictureCost)
                    while done == nil, now() - start < 9000 { await wait(5) }
                    await wait(400)
                    let frames = recorder.take().filter { $0.time * 1000 >= start }
                    // Frames that still show the old page do not count, only what follows it.
                    let new = frames.drop { Picture.difference($0.look, green) < 4 }
                    if let first = new.first { shown.append(first.time * 1000 - start) }
                    ready.append(done ?? .nan)
                    for frame in new {
                        total += 1
                        let far = Picture.difference(frame.look, target)
                        worst = max(worst, far)
                        if Picture.variation(frame.look) < 3 { blank += 1 } else if far > 6 { wrong += 1 }
                    }
                }
                print("  \(way.rawValue): something to see after \(Stats(shown)) ms, live after \(Stats(ready)) ms, app busy for \(Stats(busy)) ms, picture sent in \(Stats(cost)) ms; "
                    + "\(total) new frames, \(blank) blank, \(wrong) wrong, largest difference \(Int(worst))")
                let at = await js(tab, "return (document.getElementById('s') ?? document.scrollingElement).scrollTop") as? Double ?? -1
                if abs(at - 3000) > 1 { print("  the page is now at \(at), not 3000") }
            }
        }
        await recorder.stop()
    }

    // MARK: Where the time of a new tab goes

    func newTab() async {
        let site = await PageServer().start()
        await wait(800)
        let page = await open(site.appending(path: "article"))
        var parts: [String: [Double]] = [:]
        for _ in 0..<30 {
            browser.select(page)
            await wait(250)
            let start = now()
            browser.mark = { [self] name in parts[name, default: []].append(now() - start) }
            browser.newTab(nil)
            parts["9 new tab returned", default: []].append(now() - start)
            CATransaction.flush()
            parts["9b drawn", default: []].append(now() - start)
            browser.mark = nil
            browser.close(browser.selected!)
            await wait(50)
        }
        for (name, times) in parts.sorted(by: { $0.key < $1.key }) { print("\(name): \(Stats(times)) ms") }

        // The same through the menu, as a key press arrives.
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: browser.window.windowNumber, context: nil, characters: "t", charactersIgnoringModifiers: "t",
                                     isARepeat: false, keyCode: 17)!
        var reached: [Double] = [], returned: [Double] = []
        for _ in 0..<30 {
            browser.select(page)
            await wait(250)
            let start = now()
            browser.mark = { [self] name in if name == "1 start" { reached.append(now() - start) } }
            _ = (NSApp as! BrowserApplication).tabsMenu!.performKeyEquivalent(with: event)
            returned.append(now() - start)
            browser.mark = nil
            if browser.selected !== page { browser.close(browser.selected!) }
            await wait(50)
        }
        print("through the menu: reached after \(Stats(reached)) ms, returned after \(Stats(returned)) ms")
    }

    /// The same with the app in front and a real key press through the queue. Stops when somebody uses the Mac.
    func keys() async {
        let site = await PageServer().start()
        await wait(800)
        let page = await open(site.appending(path: "article"))
        var parts: [String: [Double]] = [:]
        for _ in 0..<20 {
            let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
            guard idle > 3, NSApp.isActive, browser.window.isKeyWindow else { print("stopped: in use or not in front"); exit(3) }
            browser.select(page)
            await wait(250)
            let start = now()
            browser.mark = { [self] name in parts[name, default: []].append(now() - start) }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSApp.postEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: browser.window.windowNumber, context: nil, characters: "t",
                                                 charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17)!, atStart: false)
            }
            await wait(200)
            browser.mark = nil
            if browser.selected !== page { browser.close(browser.selected!) }
            await wait(50)
        }
        for (name, times) in parts.sorted(by: { $0.key < $1.key }) { print("\(name): \(Stats(times)) ms") }
    }

    // MARK: How the window looks

    /// Draws the window's own layers to a file, so it works with the display off. The page is its picture.
    func look() async {
        let site = await PageServer().start()
        var tabs: [Tab] = []
        for page in ["article", "app", "drawn"] { tabs.append(await open(site.appending(path: page))) }
        browser.close(browser.tabs[0])
        browser.select(tabs[2])
        await wait(300)
        await browser.sleep([tabs[1]])
        await wait(300)
        browser.select(tabs[0])
        await wait(300)
        for name in ["light", "dark"] {
            browser.window.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
            browser.area.show(tabs[0].webView!, cover: tabs[0].picture)
            await wait(300)
            draw("look-" + name)
        }
        print("saved")
    }

    private func draw(_ name: String) {
        let root = browser.window.contentView!.superview!
        root.layoutSubtreeIfNeeded()
        root.displayIfNeeded()
        let size = root.bounds.size
        let c = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: 2, y: 2)
        root.layer!.render(in: c)
        save(c.makeImage()!, name)
    }

    // MARK: Bangs in the address bar

    func bangs() async {
        let box = browser.omnibox
        box.suggestsFromWeb = false
        var went: URL?
        box.onGo = { went = $0 }
        func start() { box.dismiss(); box.field.stringValue = ""; browser.window.makeFirstResponder(nil); browser.window.makeFirstResponder(box.field) }
        func type(_ text: String) { for c in text { box.field.currentEditor()!.insertText(String(c)) } }
        func press(_ key: Selector) { (box.field.currentEditor() as! NSTextView).doCommand(by: key) }
        func expect(_ what: String, _ got: String, _ wanted: String) { print("  \(got == wanted ? "ok  " : "BAD ") \(what): \(got)\(got == wanted ? "" : ", not \(wanted)")") }
        func state() -> String { "[\(box.site.name)] \(box.field.stringValue)" }
        let enter = #selector(NSResponder.insertNewline(_:)), tab = #selector(NSResponder.insertTab(_:))
        let delete = #selector(NSResponder.deleteBackward(_:)), down = #selector(NSResponder.moveDown(_:))

        start(); type("!w red kite")
        expect("bang first", state(), "[Wikipedia] red kite")
        await wait(300)
        draw("bang-words")
        press(enter)
        expect("Return", went?.absoluteString ?? "nothing", "https://wikipedia.org/w/index.php?search=red+kite")
        start(); type("red kite !w")
        expect("bang last, no space", state(), "[] red kite !w")
        press(enter)
        expect("Return", went?.absoluteString ?? "nothing", "https://wikipedia.org/w/index.php?search=red+kite")
        start(); type("red kite !w ")
        expect("bang last, space", state(), "[Wikipedia] red kite ")
        start(); type("red kite !wik")
        await wait(300)
        draw("bang-list")
        press(down)
        print("       first in the list: \(state())")
        press(tab)
        expect("Tab takes the bang", box.field.stringValue + (box.site.name.isEmpty ? "|none" : ""), "red kite ")
        start(); type("!w kite")
        (box.field.currentEditor() as! NSTextView).setSelectedRange(NSRange(location: 0, length: 0))
        press(delete)
        expect("Delete at the start", state(), "[] !w kite")
        type("ikipedia ")
        expect("another bang instead", state(), "[Wikipedia] kite")
        start(); type("!no-such-bang kite")
        expect("unknown bang", state(), "[] !no-such-bang kite")
        press(enter)
        expect("Return", went?.absoluteString ?? "nothing", "https://duckduckgo.com/?q=%21no-such-bang+kite")
        start(); type("hello! there")
        expect("ordinary text", state(), "[] hello! there")
        start(); type("!w "); press(enter)
        expect("bang alone", went?.absoluteString ?? "nothing", "https://wikipedia.org/")
        start(); type("!w kite"); box.dismiss()
        expect("leaving the field", box.site.name, "")
        box.keystrokeCosts = []
        for _ in 0..<20 { start(); type("red kite !wik") }
        print("  each key: \(Stats(box.keystrokeCosts)) µs")
    }
}
