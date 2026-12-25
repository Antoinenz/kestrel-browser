import AppKit
import WebKit

/// Usage: Spike1 [proton] [ubol]              opens a window to use by hand (default: both)
///        Spike1 --check-ubol [--off]         measures blocking, then quits
///        Spike1 --check-proton [folder]      checks start, popup and page messaging, saves pictures, then quits
@main struct Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let args = Array(CommandLine.arguments.dropFirst())
    var host: ExtensionHost!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let automated = args.contains { $0.hasPrefix("--check") }
        NSApp.setActivationPolicy(automated ? .accessory : .regular)
        NSApp.mainMenu = menu()
        if args.contains("--keep-running") || automated && !args.contains("--check-visibility") { inactivePolicy = .none }
        host = ExtensionHost(persistent: !args.contains("--fresh"), allowsClipboard: !automated)
        host.browser.window.center()
        if automated { host.browser.showSliver(hidden: args.contains("--hidden")) } else {
            host.browser.window.makeKeyAndOrderFront(nil); NSApp.activate()
        }
        Task {
            if args.contains("--check-visibility") { await checkVisibility(); exit(0) }
            if args.contains("--check-popup") { await checkPopup(); exit(0) }
            if args.contains("--check-ubol") { await checkUBOL(); exit(0) }
            if args.contains("--check-proton") { await checkProton(); exit(0) }
            for known in [KnownExtension.ubol, .proton] where args.isEmpty || args.contains(known.name) {
                do { _ = try await host.load(known) } catch { log("\(known.name) failed: \(error)") }
            }
            host.browser.open(URL(string: "https://example.com")!)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Does a page keep running while its window cannot be seen? Add --hidden to put the window behind everything.
    func checkVisibility() async {
        let tab = host.browser.addTab()
        await tab.load(URL(string: "https://example.com")!)
        let view = tab.webView
        log("view \(Int(view.frame.width))x\(Int(view.frame.height)), window visible: \(host.browser.window.occlusionState.contains(.visible))")
        for (name, js) in [("state", "return document.visibilityState"),
                           ("10 timers of 100 ms", "const t = Date.now(); for (let i = 0; i < 10; i++) await new Promise(r => setTimeout(r, 100)); return (Date.now() - t) + ' ms'"),
                           ("animation frame", "return await new Promise(r => { requestAnimationFrame(() => r('fired')); setTimeout(() => r('not within 2 s'), 2000) })"),
                           ("40 timers of 1 s", "const t = Date.now(); let gap = 0, last = t; for (let i = 0; i < 40; i++) { await new Promise(r => setTimeout(r, 1000)); gap = Math.max(gap, Date.now() - last); last = Date.now() } return (Date.now() - t) + ' ms, longest gap ' + gap + ' ms'")] {
            let t = Date()
            var answer: String?
            view.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { answer = (try? $0.get()) as? String ?? "error" }
            while answer == nil, ms(since: t) < 75_000 { try? await Task.sleep(for: .milliseconds(20)) }
            log("\(name): \(answer ?? "no answer in 75 s")")
        }
    }

    /// Clicks each extension button for real and watches whether its popup stays open for 6 s.
    func checkPopup() async {
        for known in [KnownExtension.ubol, .proton] {
            do { _ = try await host.load(known) } catch { return log("\(known.name) failed: \(error)") }
        }
        let tab = host.browser.addTab()
        await tab.load(URL(string: "https://example.com")!)
        try? await Task.sleep(for: .seconds(3))
        for context in host.browser.contexts {
            let name = context.webExtension.displayName ?? "?"
            (host.browser.button(for: context) as? NSButton)?.performClick(nil)
            var opened: Date?, closedAfter: Int?
            let t = Date()
            while ms(since: t) < 8000, closedAfter == nil {
                let shown = context.action(for: tab)?.popupPopover?.isShown ?? false
                if shown, opened == nil { opened = Date(); log("\(name): popup open") }
                if let opened, !shown { closedAfter = ms(since: opened) }
                if let opened, ms(since: opened) > 6000 { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            log("\(name): \(opened == nil ? "never opened" : closedAfter.map { "closed by itself after \($0) ms" } ?? "stayed open")")
            context.action(for: tab)?.closePopup()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    // MARK: uBlock Origin Lite

    static let adURLs = [
        "https://securepubads.g.doubleclick.net/tag/js/gpt.js",
        "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js",
        "https://www.google-analytics.com/analytics.js",
        "https://connect.facebook.net/en_US/fbevents.js",
        "https://static.ads-twitter.com/uwt.js",
        "https://cdn.taboola.com/libtrc/unip/loader.js",
    ]
    static let controlURL = "https://cdn.jsdelivr.net/npm/jquery@3.7.1/dist/jquery.min.js"

    /// Loads each script in the page and reports which ones arrived.
    func probe(_ tab: SpikeTab, _ urls: [String]) async -> [String: String] {
        let js = """
        return Object.fromEntries(await Promise.all(urls.map(u => new Promise(done => {
          const s = document.createElement('script');
          s.onload = () => done([u, 'loaded']); s.onerror = () => done([u, 'blocked']);
          setTimeout(() => done([u, 'timeout']), 10000);
          s.src = u + '?' + Math.random(); document.head.append(s);
        }))))
        """
        return (try? await tab.webView.callAsyncJavaScript(js, arguments: ["urls": urls], in: nil, contentWorld: .page)) as? [String: String] ?? [:]
    }

    /// uBOL swaps some scripts for harmless stand-ins, which also fire `load`. Only the real ones leave these behind.
    static let realScriptMarks = """
    return { 'gpt.js': !!window.googletag?.getVersion?.(), 'adsbygoogle.js': Object.keys(window).some(k => k.startsWith('google_') ),
             'analytics.js': 'gaplugins' in window }
    """

    func checkUBOL() async {
        let folder = args.last.flatMap { $0.hasPrefix("-") ? nil : URL(fileURLWithPath: $0) }
        var context: WKWebExtensionContext?
        let start = Date()
        if !args.contains("--off") {
            do { context = try await host.load(.ubol) } catch { return log("failed: \(error)") }
        }
        let tab = host.browser.addTab()
        await tab.load(URL(string: "https://example.com")!)
        let canary = Self.adURLs[3]
        while context != nil, ms(since: start) < 90_000 {
            if await probe(tab, [canary])[canary] == "blocked" { log("blocking starts \(ms(since: start)) ms after launch"); break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await tab.load(URL(string: "https://example.com")!)
        let result = await probe(tab, Self.adURLs)
        for u in Self.adURLs { log("  \(result[u] ?? "?")  \(URL(string: u)!.host()!)") }
        log("  \(await probe(tab, [Self.controlURL])[Self.controlURL] ?? "?")  control: \(URL(string: Self.controlURL)!.host()!)")
        try? await Task.sleep(for: .seconds(2))
        let real = try? await tab.webView.callAsyncJavaScript(Self.realScriptMarks, arguments: [:], in: nil, contentWorld: .page) as? [String: Bool]
        log("real script ran: \((real ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        guard let context else { return }
        host.popupShown = { action in
            guard let view = action.popupWebView else { return log("popup has no web view") }
            Task { await self.inspectPopup(view, folder, "ubol-popup") }
        }
        context.performAction(for: tab)
        try? await Task.sleep(for: .seconds(4))
        host.reportErrors(context)
    }

    // MARK: Proton Pass

    func checkProton() async {
        let folder = args.last.flatMap { $0.hasPrefix("-") ? nil : URL(fileURLWithPath: $0) }
        let context: WKWebExtensionContext
        do { context = try await host.load(.proton) } catch { return log("failed: \(error)") }
        let t = Date()
        do { try await context.loadBackgroundContent(); log("background started in \(ms(since: t)) ms") }
        catch { log("background failed: \(error.localizedDescription)") }
        try? await Task.sleep(for: .seconds(8))
        host.reportErrors(context)
        for (i, tab) in host.browser.tabs.enumerated() {
            await picture(tab.webView, folder, "tab\(i)")
            log("tab \(i): \(redacted(tab.webView.url)) \(tab.webView.title ?? "")")
        }

        let page = host.browser.addTab()
        await page.load(URL(string: "https://account.proton.me/login")!)
        try? await Task.sleep(for: .seconds(4))
        let js = """
        const api = globalThis.browser ?? globalThis.chrome;
        if (!api?.runtime?.sendMessage) return 'no runtime.sendMessage in the page';
        return await Promise.race([
          api.runtime.sendMessage(id, {type: 'pass-installed'}).then(r => 'reply: ' + JSON.stringify(r), e => 'error: ' + e),
          new Promise(r => setTimeout(() => r('timed out'), 8000))]);
        """
        let reply = try? await page.webView.callAsyncJavaScript(js, arguments: ["id": KnownExtension.proton.identifier], in: nil, contentWorld: .page)
        log("account.proton.me to extension: \(reply ?? "script failed")")
        await picture(page.webView, folder, "account")

        await page.load(URL(string: "https://webauthn.io")!)
        try? await Task.sleep(for: .seconds(3))
        let wrapped = try? await page.webView.callAsyncJavaScript(
            "return String(navigator.credentials?.create).includes('[native code]') ? 'native' : 'wrapped by the extension'",
            arguments: [:], in: nil, contentWorld: .page)
        log("webauthn.io navigator.credentials.create: \(wrapped ?? "script failed")")

        host.popupShown = { action in
            guard let view = action.popupWebView else { return log("popup has no web view") }
            Task { await self.inspectPopup(view, folder, "proton-popup") }
        }
        context.performAction(for: page)
        try? await Task.sleep(for: .seconds(7))
        host.reportErrors(context)
    }

    /// Shows the popup's web view in the main window, because a web view outside any window gives an empty picture.
    func inspectPopup(_ view: WKWebView, _ folder: URL?, _ name: String) async {
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 600)
        host.browser.window.contentView?.addSubview(view)
        try? await Task.sleep(for: .seconds(3))
        let text = try? await view.callAsyncJavaScript("return document.body.innerText.replace(/\\s+/g, ' ').trim().slice(0, 200)",
                                                       arguments: [:], in: nil, contentWorld: .page)
        log("\(name) text: \(text ?? "script failed")")
        // Pages that nobody can see (covered window, display off) never run their fade-ins, so end them by hand.
        let ended = try? await view.callAsyncJavaScript("""
            const all = document.getAnimations(), names = all.map(a => a.animationName ?? a.transitionProperty ?? 'script');
            all.forEach(a => { try { a.finish() } catch {} });
            return document.visibilityState + ', unfinished animations: ' + (names.join(', ') || 'none')
            """, arguments: [:], in: nil, contentWorld: .page)
        log("\(name) \(ended ?? "script failed")")
        try? await Task.sleep(for: .milliseconds(300))
        await picture(view, folder, name)
    }

    func picture(_ view: WKWebView, _ folder: URL?, _ name: String) async {
        guard let folder else { return }
        let image: NSImage
        do { image = try await view.takeSnapshot(configuration: nil) } catch { return log("no picture of \(name): \(error.localizedDescription), in a window: \(view.window != nil), size \(view.frame.size)") }
        guard let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return log("no picture of \(name)") }
        try? png.write(to: folder.appendingPathComponent("\(name).png"))
        log("saved \(name).png (\(Int(image.size.width))x\(Int(image.size.height)))")
    }

    // Without an Edit menu, copy and paste do not work in web views.
    private func menu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu(); app.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector((action)), keyEquivalent: key)
        }
        for sub in [app, edit] { let item = NSMenuItem(); item.submenu = sub; main.addItem(item) }
        return main
    }
}
