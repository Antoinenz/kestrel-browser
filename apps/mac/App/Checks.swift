#if DEBUG
import AppKit
import BrowserCore
import CryptoKit
import Network
import ScreenCaptureKit
import WebKit

/// Drives the real app against pages from its own small server. `Kestrel --check` runs everything; the window stays
/// behind the others, and nothing touches the user's profile. Pictures of the window go to the folder in CHECK_PICTURES.
final class Checks {
    private var session: Session
    private let folder: URL
    private var failures = 0
    private let site: URL

    static func start(_ name: String) {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            let checks = await Checks()
            if name == "--check-update" { await checks.update() } else { await checks.run() }
            exit(checks.failures == 0 ? 0 : 1)
        }
    }

    private init() async {
        folder = FileManager.default.temporaryDirectory.appending(path: "browser-check-\(getpid())")
        site = await TestSite.start()
        session = try! Session(folder: folder)
        session.downloads.folder = folder.appending(path: "Downloads")
        try! FileManager.default.createDirectory(at: session.downloads.folder, withIntermediateDirectories: true)
    }

    private func expect(_ ok: Bool, _ what: String) {
        print(ok ? "ok    " : "WRONG ", what)
        if !ok { failures += 1 }
    }
    /// Waits for it for up to ten seconds.
    @discardableResult private func until(_ what: String, _ test: () async -> Bool) async -> Bool {
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .seconds(10) {
            if await test() { expect(true, what); return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        expect(false, what)
        return false
    }
    private func js(_ tab: Tab?, _ script: String) async -> Any? { try? await tab?.webView?.callAsyncJavaScript(script, contentWorld: .page) }
    private func number(_ tab: Tab?, _ script: String) async -> Int { await js(tab, script) as? Int ?? -1 }

    private func run() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = session.newWindow()
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        expect(window.window.firstResponder === window.omnibox.field.currentEditor(), "a new window is ready for typing")
        await picture(window, "1-new-tab")

        // Pages and tabs
        window.go(to: site.appending(path: "article"))
        let first = window.selected!
        await until("a page loads") { first.title == "Article" && !first.isLoading }
        await until("the page opens where it was scrolled") { _ = await js(first, "scrollTo(0, 3000)"); return await number(first, "return scrollY") == 3000 }
        await picture(window, "2-page")
        window.newTab(nil)
        let second = window.selected!
        expect(second !== first && window.tabs.count == 2, "a new tab is selected")
        window.go(to: site.appending(path: "other"))
        await until("the second page loads") { second.title == "Other" && !second.isLoading }
        await until("the page that was left has its picture") { first.picture != nil }
        await until("history suggests the page") { !window.profile.core.suggest(text: "arti", limit: 3).isEmpty }

        // Sleep
        await window.sleep([first])
        expect(first.isAsleep, "the first tab sleeps")
        await picture(window, "3-sleeping-tab")
        window.select(first)
        await until("it wakes") { first.isReady }
        let woke = await number(first, "return Math.round(scrollY)")
        expect(woke == 3000, "at the same place (\(woke) of 3000)")

        // Waking out of sight, as when the app starts behind other windows
        window.select(second)
        await until("the first tab can sleep again") { first.picture != nil && first.webView?.superview == nil }
        await window.sleep([first])
        window.window.orderOut(nil)
        window.select(first)
        try? await Task.sleep(for: .seconds(9))
        window.window.orderBack(nil)
        await until("a page that woke out of sight is at its place") { await number(first, "return Math.round(scrollY)") == 3000 }

        // Closing and opening again
        let bottom = await number(first, "return scrollY")
        window.close(first)
        expect(window.selected === second, "closing a tab selects the other one")
        window.reopenTab(nil)
        expect(window.selected === first, "it opens again")
        await until("still at the same place") { await number(first, "return scrollY") == bottom }
        window.close(first)
        await until("a closed tab gives its memory back") { first.isAsleep }
        window.reopenTab(nil)
        await until("and still comes back") { first.isReady }
        await until("at the same place too") { await number(first, "return scrollY") == bottom }

        // Links
        _ = await js(first, "document.querySelector('#blank').click()")
        await until("a link for a new tab opens one beside its page") { window.tabs.count == 3 && window.tabs[1].title == "Other" }
        window.close(window.tabs[1])
        expect(window.selected === first, "closing it leads back")
        window.pin(second, true)
        expect(window.tabs.first === second && second.isPinned, "a pinned tab goes first")
        window.open(URLRequest(url: site.appending(path: "app")), from: first, select: false)
        let app = window.tabs[2]
        await until("a tab loads in the background") { app.title == "App" && window.selected === first }

        // Trouble
        window.go(to: URL(string: "http://127.0.0.1:9/")!)
        await until("a page that cannot be opened says so") { if case .failed = first.trouble { true } else { false } }
        await picture(window, "4-message")
        expect(first.canGoBack, "the page before it is still there")
        window.pageBack(nil)
        expect(first.trouble == nil && first.title == "Article", "and going back shows it")
        // The wheel ends the time in which the app keeps the old place.
        _ = await js(first, "dispatchEvent(new Event('wheel')); const e = document.querySelector('textarea'); e.focus(); document.execCommand('insertText', false, 'Half a message'); scrollTo(0, 2000)")
        try? await Task.sleep(for: .milliseconds(1500))
        let old = first.process
        kill(old, SIGKILL)
        await until("a page whose process dies comes back") { first.isReady && first.process != old && first.process > 0 }
        await until("with what was typed") { await js(first, "return document.querySelector('textarea').value") as? String == "Half a message" }
        await until("and where it was scrolled") { await number(first, "return Math.round(scrollY)") == 2000 }

        // Finding words and answering messages
        window.findInPage(nil)
        window.find.look(for: "part 7")
        await until("words are found in the page") { await js(first, "return getSelection().toString().toLowerCase()") as? String == "part 7" }
        window.find.look(for: "nowhere to be found")
        await until("or not") { window.find.says == String(localized: "Not found") }
        await picture(window, "7-find")
        window.find.close()
        _ = await js(first, "setTimeout(() => window.answer = confirm('Shall we?'), 200)")
        await until("a page can ask a question") { window.window.attachedSheet != nil }
        window.window.sheets.first?.defaultButtonCell?.performClick(nil)
        await until("and gets the answer") { await js(first, "return window.answer") as? Bool == true }

        // Downloads
        _ = await js(first, "document.querySelector('#file').click()")
        let file = session.downloads.folder.appending(path: "notes.txt")
        await until("a download arrives") { if case .done? = session.downloads.items.first?.state { true } else { false } }
        expect((try? String(contentsOf: file, encoding: .utf8)) == "Some notes", "with its contents")
        expect((try? file.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties != nil, "and marked as from the web")
        _ = await js(first, "document.querySelector('#file').click()")
        await until("a second one gets another name") { session.downloads.items.first?.file?.lastPathComponent == "notes 2.txt" }

        // Typing an address
        window.openLocation(nil)
        for letter in "art" { (window.omnibox.field.currentEditor() as? NSTextView)?.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        expect(!window.omnibox.list.isHidden, "typing shows suggestions")
        await picture(window, "8-suggestions")
        window.window.makeFirstResponder(first.webView)
        expect(window.omnibox.list.isHidden && window.omnibox.field.stringValue == "127.0.0.1", "which go away with the focus")

        // Keys that pages keep
        let keys = folder.appending(path: "Keys/check")
        let key = await PageKey(file: keys).value, same = await PageKey(file: keys).value, other = await PageKey(file: nil).value
        expect(key?.count == 16 && key == same && key != other, "a profile keeps its key")
        expect((try? FileManager.default.attributesOfItem(atPath: keys.path)[.posixPermissions] as? Int) == 0o600, "which only this user can read")

        // Private
        var hidden = session.newWindow(isPrivate: true)
        hidden.go(to: site.appending(path: "article"))
        await until("a private page loads") { hidden.selected?.title == "Article" }
        await picture(hidden, "5-private")
        hidden.window.close()
        weak let gone = hidden
        hidden = window
        await until("a closed window is gone from memory") { gone == nil }

        // Quitting and coming back
        window.zoomIn(nil)
        let titles = window.tabs.map(\.title)
        try? await Task.sleep(for: .milliseconds(300))
        let place = await number(first, "return Math.round(scrollY)")
        await session.finish()
        expect(session.storage.takeError() == nil, "everything is written")
        // AppKit does this when the app quits.
        window.window.close()
        session = try! Session(folder: folder)
        expect(session.restore(), "the window comes back")
        let again = session.windows[0]
        expect(session.windows.count == 1 && again.tabs.map(\.title) == titles, "without the private one, with the same tabs")
        expect(again.tabs[0].isPinned && again.selected?.title == "Article", "the same one pinned, the same one selected")
        await until("its page wakes") { again.selected?.isReady == true }
        await until("at the place it had (\(place))") { abs(await number(again.selected, "return Math.round(scrollY)") - place) < 3 }
        expect(again.selected?.zoom == 1.1, "with the same zoom")
        expect(again.tabs[2].isAsleep, "the others sleep")
        await picture(again, "6-restored")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    // MARK: Updates

    /// Updates a copy of this app from the test site, and tries to fool it.
    private func update() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FileManager.default, maker = Curve25519.Signing.PrivateKey(), stranger = Curve25519.Signing.PrivateKey()
        let app = folder.appending(path: "Installed/Browser.app"), current = Updater.info(Bundle.main.bundleURL)["CFBundleShortVersionString"] as! String
        try! files.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! files.copyItem(at: Bundle.main.bundleURL, to: app)

        /// Puts a version on the test site.
        func publish(_ version: String, inside: String? = nil, id: String? = nil, minimum: String = "15.4", signedBy key: Curve25519.Signing.PrivateKey, damaged: Bool = false) {
            let new = folder.appending(path: "New/Browser.app"), zip = folder.appending(path: "new.zip")
            try? files.removeItem(at: new.deletingLastPathComponent())
            try! files.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! files.copyItem(at: Bundle.main.bundleURL, to: new)
            var info = Updater.info(new)
            info["CFBundleShortVersionString"] = inside ?? version
            if let id { info["CFBundleIdentifier"] = id }
            try! PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: new.appending(path: "Contents/Info.plist"))
            tool("/usr/bin/codesign", "--force", "-s", "-", new.path)
            try? files.removeItem(at: zip)
            tool("/usr/bin/ditto", "-c", "-k", "--keepParent", new.path, zip.path)
            var data = try! Data(contentsOf: zip)
            let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if damaged { data[data.count / 2] ^= 1 }
            let release = Updater.Release(version: version, url: site.appending(path: "new.zip"), sha256: sum, minimumSystem: minimum, notes: "Something new")
            let manifest = try! JSONEncoder().encode(release)
            TestSite.files = ["/new.zip": data, "/update.json": manifest, "/update.json.sig": try! key.signature(for: manifest)]
        }
        func tool(_ path: String, _ arguments: String...) {
            let process = Process()
            (process.executableURL, process.arguments, process.standardError) = (URL(filePath: path), arguments, FileHandle.nullDevice)
            try! process.run()
            process.waitUntilExit()
        }
        func installed() -> String? { Updater.info(app)["CFBundleShortVersionString"] as? String }
        func refuses(_ what: String) async {
            let updater = Updater(feed: site, key: maker.publicKey.rawRepresentation, app: app)!
            let problem: String
            do { try await updater.look(); problem = "" } catch { problem = error.localizedDescription }
            expect(updater.ready == nil && !problem.isEmpty, "\(what): \(problem)")
        }

        expect(Updater.isNewer("0.10.0", than: "0.9.3") && !Updater.isNewer("0.9.3", than: "0.10.0") && !Updater.isNewer("1.0.0", than: "1.0.0"), "versions are compared as numbers")
        publish("99.0.0", signedBy: stranger)
        await refuses("an update signed by someone else is refused")
        publish("99.0.0", signedBy: maker, damaged: true)
        await refuses("a damaged one is refused")
        publish("99.0.0", inside: "0.0.1", signedBy: maker)
        await refuses("an old version that calls itself new is refused")
        publish("99.0.0", id: "com.example.other", signedBy: maker)
        await refuses("another app is refused")
        publish("99.0.0", minimum: "99.0", signedBy: maker)
        await refuses("one for a newer macOS is refused")

        let updater = Updater(feed: site, key: maker.publicKey.rawRepresentation, app: app)!
        publish(current, signedBy: maker)
        try? await updater.look()
        expect(updater.ready == nil, "the version that is installed is not an update")
        publish("99.0.0", signedBy: maker)
        do { try await updater.look() } catch { print("      ", error.localizedDescription) }
        expect(updater.ready?.release.version == "99.0.0", "a newer one gets ready")
        expect(installed() == current, "without touching the app")
        publish("99.0.1", signedBy: maker)
        try? await updater.look()
        expect(updater.ready?.release.version == "99.0.1", "and makes room for an even newer one")

        session = try! Session(folder: folder, updater: updater)
        let window = session.newWindow()
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        await picture(window, "9-update")

        // Without the right to write there, it fails and leaves everything as it was.
        let home = app.deletingLastPathComponent()
        try! files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.path)
        expect((try? updater.install()) == nil && installed() == current && Updater.isIntact(app), "where the app cannot write, nothing changes")
        try! files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path)
        do { try updater.install() } catch { print("      ", error.localizedDescription) }
        expect(installed() == "99.0.1" && Updater.isIntact(app), "it is put in place, whole")
        expect((try? files.contentsOfDirectory(atPath: home.path)) == ["Browser.app"] && updater.ready == nil, "and nothing is left behind")
        let marks = (try? app.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties
        expect(marks == nil, "macOS will open it without a question")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    private func picture(_ window: BrowserWindow, _ name: String) async {
        guard let to = ProcessInfo.processInfo.environment["CHECK_PICTURES"] else { return }
        try? await Task.sleep(for: .milliseconds(400))
        guard let content = try? await SCShareableContent.currentProcess,
              let target = content.windows.first(where: { $0.windowID == CGWindowID(window.window.windowNumber) }) else { return }
        let c = SCStreamConfiguration()
        (c.width, c.height) = (Int(window.window.frame.width * 2), Int(window.window.frame.height * 2))
        (c.showsCursor, c.ignoreShadowsSingleWindow) = (false, true)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: c),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(filePath: to).appending(path: name + ".png"))
    }
}

/// Pages served from inside the app, so results do not depend on the internet.
private enum TestSite {
    /// More than pages, for the updates.
    static var files: [String: Data] = [:]
    static let look = "<style>body{font:16px system-ui;margin:0 auto;max-width:900px;padding:20px} .b{height:160px;border-radius:12px;margin:20px 0}</style>"
    static func blocks(_ n: Int) -> String {
        (0..<n).map { "<h2>Part \($0)</h2><p>\(String(repeating: "Some words about part \($0). ", count: 25))</p><div class=b style='background:hsl(\($0 * 47 % 360) 70% 55%)'></div>" }.joined()
    }
    static let pages = [
        "/article": "<title>Article</title>\(look)<a id=blank target=_blank href=/other>Other</a> <a id=file href=/notes>Notes</a><textarea></textarea>\(blocks(60))",
        "/other": "<title>Other</title><style>body{margin:0;background:#0a7a4a;color:#fff;font:40px system-ui;padding:40px}</style>Another page",
        "/app": "<title>App</title>\(look)<div id=s></div><script>setTimeout(()=>s.innerHTML='Ready',100)</script>",
        "/notes": "Some notes",
    ]

    static func start() async -> URL {
        let listener = try! NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { c in
            c.start(queue: .main)
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                MainActor.assumeIsolated {
                    let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first?.split(separator: "?").first.map(String.init) ?? ""
                    let body = pages[path].map { Data($0.utf8) } ?? files[path], extra = path == "/notes" ? "Content-Disposition: attachment; filename=notes.txt\r\n" : ""
                    let head = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\n\(extra)Content-Type: text/html; charset=utf-8\r\nContent-Length: \(body?.count ?? 0)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                    c.send(content: Data(head.utf8) + (body ?? Data()), completion: .contentProcessed { _ in c.cancel() })
                }
            }
        }
        await withCheckedContinuation { done in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume() } }
            listener.start(queue: .main)
        }
        return URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
    }
}
#endif
