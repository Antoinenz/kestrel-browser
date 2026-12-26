#if DEBUG
import AppKit
import BrowserCore
import CryptoKit
import Network
import OSLog
import ScreenCaptureKit
import SwiftUI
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
        if name == "--check-relaunch-copy" { return getUpdated() }
        Task {
            let checks = await Checks()
            switch name {
            case "--check-update": await checks.update()
            case "--check-menus": await checks.menus()
            case "--check-extensions": await checks.extensions()
            case "--check-installed": await checks.installedExtensions()
            case "--check-profiles": await checks.profiles()
            case "--check-import": await checks.importing()
            case "--check-side": await checks.tabsAtTheSide()
            case "--check-typing": await checks.typing()
            case "--check-address": await checks.address()
            case "--check-edges": await checks.edges()
            case "--check-choices": await checks.choices()
            case "--check-report": await checks.report()
            case "--check-sync": await checks.sync()
            case "--check-home": await checks.homePage()
            case "--check-motion": await checks.motion()
            case "--check-loading": await checks.loading()
            case "--check-card": await checks.tabCard()
            case "--check-servers": await checks.servers()
            case "--check-buttons": await checks.buttonMenus()
            case "--check-tabs": await checks.tabMenus()
            case "--check-sound": await checks.sound()
            case "--check-kept": await checks.keptExtensions()
            case "--check-pictures": await checks.picturesForReadme()
            default: await checks.run()
            }
            exit(checks.failures == 0 ? 0 : 1)
        }
    }

    private init() async {
        folder = FileManager.default.temporaryDirectory.appending(path: "browser-check-\(Self.keptProfile ?? "\(getpid())")")
        site = await TestSite.start()
        session = try! Session(folder: folder)
        session.downloads.elsewhere = folder.appending(path: "Downloads")
        try! FileManager.default.createDirectory(at: session.downloads.folder, withIntermediateDirectories: true)
    }

    private func expect(_ ok: Bool, _ what: String) {
        print(ok ? "ok    " : "WRONG ", what)
        if !ok { failures += 1 }
    }
    /// Waits for it. On a Mac that is busy with other things, WebKit's processes can take more than ten seconds to answer.
    @discardableResult private func until(_ what: String, _ test: () async -> Bool) async -> Bool {
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .seconds(25) {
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
        window.omnibox.isOffline = true
        for letter in "art" { (window.omnibox.field.currentEditor() as? NSTextView)?.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        expect(!window.omnibox.list.isHidden, "typing shows suggestions")
        await picture(window, "8-suggestions")
        window.window.makeFirstResponder(first.webView)
        expect(window.omnibox.list.isHidden && window.omnibox.field.stringValue.hasPrefix("127.0.0.1:"), "which go away with the focus")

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
        func publish(_ version: String, inside: String? = nil, id: String? = nil, also more: [String: Any] = [:], minimum: String = "15.4", signedBy key: Curve25519.Signing.PrivateKey, damaged: Bool = false) {
            let new = folder.appending(path: "New/Browser.app"), zip = folder.appending(path: "new.zip")
            try? files.removeItem(at: new.deletingLastPathComponent())
            try! files.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! files.copyItem(at: Bundle.main.bundleURL, to: new)
            var info = Updater.info(new)
            info["CFBundleShortVersionString"] = inside ?? version
            if let id { info["CFBundleIdentifier"] = id }
            info.merge(more) { $1 }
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
        let first = Task { try await updater.look() }
        await Task.yield()
        do { try await updater.look() } catch { print("      ", error.localizedDescription) }
        expect(updater.ready?.release.version == "99.0.0", "a newer one gets ready, also for who asks while it is on its way")
        try? await first.value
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

        // An app of another account can't leave its folder and nothing in it can be deleted. So does one without the right to write.
        func lock(_ app: URL, _ mode: Int) {
            for path in [""] + files.subpaths(atPath: app.path)! {
                let file = app.appending(path: path)
                if (try? file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map({ $0.isDirectory! && !$0.isSymbolicLink! }) == true {
                    try! files.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
                }
            }
        }
        publish("99.0.2", signedBy: maker)
        try? await updater.look()
        lock(app, 0o555)
        do { try updater.install() } catch { print("      ", error.localizedDescription) }
        expect(installed() == "99.0.2" && Updater.isIntact(app) && updater.ready == nil, "an app of another account of this Mac is replaced without a password")
        let left = try! files.contentsOfDirectory(atPath: home.path).filter { $0 != "Browser.app" }
        expect(left.count == 1 && left[0].hasPrefix(".Browser.app.") && left[0].hasSuffix(".old"), "its old version stays, hidden, as only that account can delete it")
        lock(home.appending(path: left[0]), 0o755)
        try! Data().write(to: home.appending(path: ".Browser.app.mine.old"))
        updater.removeLeftovers()
        expect(Set(try! files.contentsOfDirectory(atPath: home.path)) == ["Browser.app", ".Browser.app.mine.old"], "which it does, and deletes nothing else")
        try! files.removeItem(at: home.appending(path: ".Browser.app.mine.old"))

        // As the folder for apps of a Mac is: every administrator may write to it.
        publish("99.0.3", signedBy: maker)
        try? await updater.look()
        try! files.setAttributes([.posixPermissions: 0o775], ofItemAtPath: home.path)
        do { try updater.install() } catch { print("      ", error.localizedDescription) }
        let group = { (file: URL) in try! files.attributesOfItem(atPath: file.path)[.groupOwnerAccountID] as! Int }
        let modes = ([""] + files.subpaths(atPath: app.path)!).map { try! files.attributesOfItem(atPath: app.appending(path: $0).path)[.posixPermissions] as! Int }
        expect(installed() == "99.0.3" && Updater.isIntact(app) && modes.allSatisfy { $0 & 0o020 != 0 && $0 & 0o002 == 0 } && group(app) == group(home), "where a group may replace the app, it may also delete it")
        try! files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path)

        // What an administrator would run, here without being one.
        let odd = folder.appending(path: "It's \"odd\" $HOME/Browser.app"), next = folder.appending(path: "New/Browser.app")
        try! files.createDirectory(at: odd.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! files.copyItem(at: Bundle.main.bundleURL, to: odd)
        tool("/bin/sh", "-c", Updater.script(odd, next))
        expect(Updater.info(odd)["CFBundleShortVersionString"] as? String == "99.0.3" && Updater.isIntact(odd) && !files.fileExists(atPath: next.path)
            && (try? files.contentsOfDirectory(atPath: odd.deletingLastPathComponent().path)) == ["Browser.app"], "an administrator can replace it, whatever the folder is called")
        tool("/bin/sh", "-c", Updater.script(odd, next))
        expect(Updater.info(odd)["CFBundleShortVersionString"] as? String == "99.0.3" && Updater.isIntact(odd), "and gets the old one back if the new one is gone")

        let marks = (try? app.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties
        expect(marks == nil, "macOS will open it without a question")

        let panels = Panels(), page = SettingsWindow(session: session, updater: updater)
        panels.show("Settings") { page.window() }
        page.show(.updates)
        expect(panels.window("Settings")?.title == "Updates", "the settings have a page for updates")
        await picture(panels.window("Settings")!, "11-updates")
        panels.close("Settings")

        // The whole way, in another copy that runs by itself: it finds the update, “Relaunch Now” is clicked, and the new one opens.
        // It gets a name of its own, so that macOS does not take it for the app that is used for trying things out.
        publish("1.0.0", id: Self.otherApp, signedBy: maker)
        try! files.removeItem(at: app)
        try! files.moveItem(at: folder.appending(path: "New/Browser.app"), to: app)
        // What a browser writes counts as from the web, and macOS would ask on the screen before opening it.
        tool("/usr/bin/xattr", "-dr", "com.apple.quarantine", app.path)
        publish("99.0.0", id: Self.otherApp, also: ["LSBackgroundOnly": true], signedBy: maker)
        // The app belongs to another account here too. Not if that failed above, because then it would ask for a password.
        if failures == 0 { lock(app, 0o555) }
        let copy = Process(), start = ContinuousClock.now
        (copy.executableURL, copy.arguments) = (app.appending(path: "Contents/MacOS/\(Bundle.main.executableURL!.lastPathComponent)"), ["--check-relaunch-copy"])
        copy.environment = ProcessInfo.processInfo.environment.merging([
            "CFFIXED_USER_HOME": folder.path, "CHECK_FEED": site.absoluteString,
            "CHECK_KEY": maker.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined(),
        ]) { $1 }
        try! copy.run()
        await until("“Relaunch Now” lets the app quit") { !copy.isRunning }
        if copy.isRunning { copy.terminate() }
        copy.waitUntilExit()
        print("       after", ContinuousClock.now - start, copy.terminationReason == .exit ? "by itself, with" : "by the signal", copy.terminationStatus)
        expect(installed() == "99.0.0" && Updater.isIntact(app), "with the new version in place")
        let mark = app.appendingPathExtension("opened")
        await until("which opens by itself") { (try? String(contentsOf: mark, encoding: .utf8)) == "99.0.0" }
        tool("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", "-u", app.path)
        for name in (try? files.contentsOfDirectory(atPath: home.path)) ?? [] where name.hasSuffix(".old") { lock(home.appending(path: name), 0o755) }
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    /// What the copies are called that `update` tries updating on.
    static let otherApp = "com.example.updated"
    /// Runs in the copy that gets updated: does what someone does who looks for updates and wants the new version now.
    private static func getUpdated() {
        let values = ProcessInfo.processInfo.environment, folder = URL(filePath: values["CFFIXED_USER_HOME"]!)
        let updater = Updater(feed: URL(string: values["CHECK_FEED"]!)!, key: Data(hex: values["CHECK_KEY"]!)!, app: Bundle.main.bundleURL)!
        let session = try! Session(folder: folder.appending(path: "Copy"), updater: updater)
        session.newWindow()
        AppDelegate.shared!.useForChecks(session, updater)
        AppDelegate.shared!.checkForUpdates(nil)
        // Clicks come from outside of every task, as those of a mouse do.
        var isClicked = false
        let clicks = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !isClicked, let button = button("Relaunch Now", in: NSApp.modalWindow?.contentView) else { return }
                isClicked = true
                button.performClick(nil)
            }
        }
        RunLoop.main.add(clicks, forMode: .common)
    }
    private static func button(_ title: String, in view: NSView?) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        for part in view?.subviews ?? [] { if let found = button(title, in: part) { return found } }
        return nil
    }
    /// Runs in the new version, which macOS opened: leaves a note, and stays until the old one has seen it.
    static func wasOpened() {
        let app = Bundle.main.bundleURL
        try? (Updater.info(app)["CFBundleShortVersionString"] as? String)?.write(to: app.appendingPathExtension("opened"), atomically: true, encoding: .utf8)
        Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { _ in exit(0) }
    }

    // MARK: Menus

    private func names(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.view == nil || !$0.title.isEmpty ? $0.title : "(view)" } }
    /// Items that do nothing when they are chosen.
    private func dead(_ menu: NSMenu) -> [String] {
        menu.items.flatMap { item -> [String] in
            if let sub = item.submenu { return dead(sub) }
            if item.isSeparatorItem || item.view != nil || item.isSectionHeader { return [] }
            guard let action = item.action else { return [item.title] }
            return (item.target ?? NSApp.target(forAction: action) as AnyObject?)?.responds(to: action) == true ? [] : [item.title]
        }
    }
    private func choose(_ title: String, in menu: NSMenu?) {
        guard let item = menu?.items.first(where: { $0.title == title }), let action = item.action else { return expect(false, "there is an item “\(title)”") }
        _ = item.target?.perform(action, with: item)
    }

    /// What a right click in the page would show. The menu itself is emptied before it opens, so nothing appears on screen.
    /// Each click gets a new window, because WebKit waits for the end of a menu that never opened.
    private func rightClick(on selector: String, first script: String = "") async -> (BrowserWindow, NSMenu)? {
        let window = session.newWindow()
        window.go(to: site.appending(path: "article"))
        for _ in 0..<200 where window.selected?.title != "Article" || window.selected?.isLoading == true { try? await Task.sleep(for: .milliseconds(20)) }
        _ = await js(window.selected, script)
        guard let view = window.selected?.webView as? PageView,
              let at = await js(window.selected, "const r = document.querySelector('\(selector)').getBoundingClientRect(); return [r.x + 5, r.y + r.height / 2]") as? [Double] else { return nil }
        let point = view.convert(NSPoint(x: at[0], y: view.isFlipped ? at[1] : view.bounds.height - at[1]), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        PageView.caught = nil
        view.mouseMoved(with: event(.mouseMoved))
        try? await Task.sleep(for: .milliseconds(200))
        view.rightMouseDown(with: event(.rightMouseDown))
        view.rightMouseUp(with: event(.rightMouseUp))
        for _ in 0..<150 where PageView.caught == nil { try? await Task.sleep(for: .milliseconds(20)) }
        guard let menu = PageView.caught else { return nil }
        print("      ", names(menu).joined(separator: " | "))
        return (window, menu)
    }

    private func menus() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = session.newWindow(), core = window.profile.core
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        expect(dead(window.menu()).isEmpty, "every item leads somewhere in an empty tab \(dead(window.menu()))")
        window.go(to: site.appending(path: "article"))
        let tab = window.selected!
        await until("a page loads") { tab.title == "Article" && !tab.isLoading }
        await until("it is in the history") { core.recentPages(text: "", limit: 5).count == 1 }

        // The three dots
        let menu = window.menu()
        print("      ", names(menu).joined(separator: " | "))
        expect(dead(menu).isEmpty, "every item leads somewhere with a page \(dead(menu))")
        expect(["New Tab", "New Window", "New Private Window", "History", "Downloads", "Bookmarks", "Extensions…", "Settings…"].allSatisfy(names(menu).contains), "the menu has what belongs there")
        for (name, other) in [("site", window.siteMenu()), ("profile", window.profileMenu()), ("tab", window.menu(for: tab)), ("extensions", window.extensionsMenu())] {
            expect(!other.items.isEmpty && dead(other).isEmpty, "so do the items of the \(name) menu: \(names(other).joined(separator: " | "))")
        }
        let bar = NSApp.mainMenu!.items.compactMap(\.submenu)
        for menu in bar { menu.delegate?.menuNeedsUpdate?(menu) }
        let able: [NSObject] = [window, window.window, window.window.contentView!, NSApp, AppDelegate.shared!, NSTextView()]
        let lost = bar.flatMap(\.items).filter { item in item.action.map { a in item.target == nil && !able.contains { $0.responds(to: a) } } ?? false }.map(\.title)
        expect(lost.filter { !["Undo", "Redo"].contains($0) }.isEmpty, "and those of the menu bar \(lost)")
        print("      ", bar.last { $0.title == "Window" }!.items.filter { !$0.keyEquivalent.isEmpty }.map { "\($0.title) \($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent) \($0.isHidden) \($0.isAlternate)" })
        let keys = bar.flatMap(\.items).filter { !$0.keyEquivalent.isEmpty && !$0.isHidden }.map { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }
        expect(Set(keys).count == keys.count, "no key is used twice \(Dictionary(grouping: keys) { $0 }.filter { $1.count > 1 }.keys)")

        // A right click
        if let (_, page) = await rightClick(on: ".b") {
            expect(Set(["Bookmark This Page", "View Page Source", "Inspect Element"]).isSubset(of: names(page)), "a right click on a page shows the browser's items and WebKit's")
        } else { expect(false, "a right click opens a menu") }
        if let (other, link) = await rightClick(on: "#blank") {
            choose("Open Link in New Tab", in: link)
            await until("a link opens in a new tab behind this one") { other.tabs.count == 2 && other.tabs[1].title == "Other" && other.selected === other.tabs[0] }
            let rest = link.items.last?.submenu ?? NSMenu()
            rest.delegate?.menuNeedsUpdate?(rest)
            expect(names(rest).contains("Settings…"), "a link's menu has the browser's items in a submenu")
        } else { expect(false, "a right click on a link opens a menu") }
        if let (_, file) = await rightClick(on: "#file") {
            choose("Download Linked File", in: file)
            await until("a link is downloaded") { FileManager.default.fileExists(atPath: self.session.downloads.folder.appending(path: "notes.txt").path) }
        } else { expect(false, "a right click on a file opens a menu") }
        if let (_, field) = await rightClick(on: "textarea", first: "const t = document.querySelector('textarea'); t.value = 'kestrel'; t.focus(); t.select()") {
            print("      ", field.items.map { $0.identifier?.rawValue ?? "-" }.joined(separator: " | "), field.automaticallyInsertsWritingToolsItems)
        }
        if let (_, words) = await rightClick(on: "h2", first: "getSelection().selectAllChildren(document.querySelector('h2'))") {
            expect(!words.allowsContextMenuPlugIns && !words.automaticallyInsertsWritingToolsItems, "macOS adds nothing to it")
            expect(names(words).contains("Search DuckDuckGo for “Part 0”"), "selected words can be searched for")
        } else { expect(false, "a right click on words opens a menu") }

        // Bookmarks and history
        window.bookmarkPage(nil)
        expect(window.isBookmarked && core.bookmarks().map(\.title) == ["Article"], "the star adds a bookmark")
        expect(window.bookmarkItems.contains { $0.title == "Article" }, "which is in the menu")
        await picture(window, "10-toolbar")
        let hidden = session.newWindow(isPrivate: true)
        hidden.go(to: site.appending(path: "article"))
        expect(hidden.isBookmarked && hidden.historyItems.isEmpty, "a private window knows bookmarks but no history")
        hidden.window.close()
        _ = await js(tab, "document.cookie = 'a=1; max-age=9999'; localStorage.b = 2")
        await window.profile.delete(since: .now.addingTimeInterval(-3600), history: true, sites: true, files: true)
        expect(core.recentPages(text: "", limit: 5).isEmpty && !core.bookmarks().isEmpty, "deleting the history leaves bookmarks")
        await until("cookies are gone") { await js(tab, "return document.cookie") as? String == "" }

        // Other windows
        let app = AppDelegate.shared!
        app.useForChecks(session)
        for (name, url) in [("Kestrel", "https://a.example/"), ("Red kite", "https://b.example/"), ("Harrier", "https://c.example/")] { core.recordVisit(url: url, title: name) }
        app.showSettings(nil)
        app.showHistory(nil)
        app.showBookmarks(nil)
        expect(["Settings", "History", "Bookmarks"].allSatisfy { app.panels.window($0)?.isVisible == true }, "settings, history and bookmarks open")
        let settings = app.panels.window("Settings")!, top = settings.frame.maxY
        for page in [SettingsWindow.Page.appearance, .search, .privacy, .extensions, .general] {
            app.openSettings(page)
            await until("the settings show \(page)") { settings.title.lowercased() == page.rawValue }
            await picture(settings, "11-\(page)")
        }
        expect(settings.frame.maxY == top, "and the window keeps its place")
        for (n, name) in ["Settings", "History", "Bookmarks"].enumerated() { await picture(app.panels.window(name)!, "\(11 + n)-\(name.lowercased())") }
        for name in ["Settings", "History", "Bookmarks"] { app.panels.close(name) }
        expect(app.panels.window("Settings") == nil, "and are gone when closed")
        UserDefaults.standard.register(defaults: ["showsStar": false, "showsExtensions": false, "showsProfile": false, "showsWholeAddress": true])
        session.followSettings()
        await picture(window, "14-fewer-buttons")
        expect(window.omnibox.field.stringValue.hasPrefix("http://") && window.omnibox.field.stringValue.hasSuffix("/article"), "the whole address can be shown")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    // MARK: Profiles

    private func profiles() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        if let work = await twoProfiles() { await deleteProfile(work) }
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }
    /// Nothing of this may be left when its data is deleted, so it has a function of its own. The second profile.
    private func twoProfiles() async -> Profile? {
        let app = AppDelegate.shared!, all = session.profiles
        app.useForChecks(session)
        let home = session.newWindow(), first = all.all[0]
        home.window.setContentSize(NSSize(width: 1240, height: 820))
        func open(_ window: BrowserWindow) async -> Tab {
            window.go(to: site.appending(path: "article"))
            let tab = window.selected!
            await until("a page loads") { tab.title == "Article" && !tab.isLoading }
            return tab
        }
        let homeTab = await open(home)
        _ = await js(homeTab, "document.cookie = 'who=home; max-age=9999'")
        home.bookmarkPage(nil)
        await session.delete(first)
        expect(all.all.count == 1 && session.windows.count == 1, "the only profile can't be deleted")

        // Another one
        let ask = Task { await session.askForNewProfile(in: home.window) }
        await until("a new profile asks for its name") { home.window.attachedSheet != nil }
        if let sheet = home.window.attachedSheet {
            func fields(_ view: NSView) -> [NSTextField] { view.subviews.flatMap { [$0].compactMap { $0 as? NSTextField } + fields($0) } }
            fields(sheet.contentView!).first { $0.isEditable }?.stringValue = " Work "
            await picture(sheet, "40-new")
            home.window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        }
        guard let work = await ask.value else { expect(false, "it is made"); return nil }
        expect(work.name == "Work" && work.shade != first.shade && all.all.count == 2, "it has the name, and a colour of its own")
        session.show(work)
        guard let office = session.front(of: work.id) else { expect(false, "it has a window"); return nil }
        expect(session.windows.count == 2 && office !== home, "going to it opens a window")
        session.show(work)
        expect(session.windows.count == 2, "going to it again doesn't open another")
        let officeTab = await open(office)
        expect(await js(officeTab, "return document.cookie") as? String == "", "it doesn't have the other's cookies")
        expect(await js(homeTab, "return document.cookie") as? String == "who=home", "which still has them")
        expect(home.isBookmarked && !office.isBookmarked, "bookmarks are apart")
        _ = await js(officeTab, "document.cookie = 'who=work; max-age=9999'; localStorage.a = 1")
        home.go(to: site.appending(path: "other"))
        await until("history is apart") { home.profile.core.recentPages(text: "", limit: 9).count == 2 && office.profile.core.recentPages(text: "", limit: 9).count == 1 }

        // What shows them
        let menu = office.profileMenu()
        print("      ", names(menu).joined(separator: " | "))
        expect(dead(menu).isEmpty && menu.items.filter { $0.state == .on }.map(\.title) == ["Work"], "the menu of the profile button lists both and marks its own")
        office.window.setContentSize(NSSize(width: 1240, height: 820))
        await picture(office, "41-work")
        all.change(work.id, name: "Studio", color: .orange)
        expect(office.profileMenu().items.contains { $0.title == "Studio" }, "it can be renamed")
        app.openSettings(.profiles)
        try? await Task.sleep(for: .milliseconds(300))
        await picture(app.panels.window("Settings")!, "42-settings")
        app.openSettings(.extensions)
        try? await Task.sleep(for: .milliseconds(300))
        await picture(app.panels.window("Settings")!, "43-extensions")
        app.panels.close("Settings")

        // The next start
        await session.finish()
        let next = try! Session(folder: folder)
        expect(next.profiles.all.map(\.name) == [first.name, "Studio"] && next.profiles[work.id]?.shade == .orange, "names and colours come back")
        let saved = (try? next.storage.windows()) ?? []
        expect(Set(saved.map(\.profile)) == [first.id, work.id], "and so do the windows of both")

        for info in all.all { session.close(info) }
        return work
    }
    private func deleteProfile(_ work: Profile) async {
        let first = session.profiles.all[0], app = AppDelegate.shared!
        // The one before has been finished, but its windows still know it.
        let old = session
        defer { withExtendedLifetime(old) {} }
        session = try! Session(folder: folder)
        app.useForChecks(session)
        _ = session.restore()
        await until("it is still signed in after the restart") { await js(session.front(of: work.id)?.selected, "return document.cookie") as? String == "who=work" }
        weak let gone = session.newWindow(in: first)
        let shell = gone!.window
        shell.close()
        await until("a closed window is let go") { gone == nil }
        shell.contentView?.needsLayout = true
        shell.layoutIfNeeded()
        await dropWhileWaking(work)
        let library = URL.libraryDirectory.appending(path: "WebKit/\(Bundle.main.bundleIdentifier!)/WebsiteDataStore/\(work.data.lowercased())")
        expect(FileManager.default.fileExists(atPath: library.path), "its data is on disk")
        let info = session.profiles[work.id]!, start = ContinuousClock.now
        let deleting = Task { await session.delete(info) }
        await until("deleting it closes its windows at once") { session.windows.map(\.profile.id) == [first.id] }
        expect(session.profiles.all.map(\.id) == [first.id], "and it is gone from the list")
        await deleting.value
        expect(!FileManager.default.fileExists(atPath: library.path), "its data is gone from the disk after \(ContinuousClock.now - start)")
        session.storage.flush()
        expect((try? session.storage.removedProfiles())?.isEmpty == true, "nothing is left to do for the next start")
        expect(session.windows[0].profile.core.recentPages(text: "", limit: 9).count >= 1 && !session.windows[0].profile.marks.bookmarks().isEmpty, "the other profile has kept everything")
    }

    /// Closes a tab's page in the middle of waking.
    private func dropWhileWaking(_ profile: Profile) async {
        let window = session.front(of: profile.id)!, tab = window.selected!
        window.newTab(nil)
        tab.sleep()
        tab.wake()
        weak let page = tab.webView
        await until("a sleeping page loads") { page?.url != nil && page?.isLoading == false }
        tab.cancelWake()
        await until("closed before it was shown, it is let go") { page == nil }
    }

    // MARK: Tabs at the side

    private func tabsAtTheSide() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Only for this run. Nothing is written.
        func set(_ isAtSide: Bool, _ width: Double = 200) {
            UserDefaults.standard.register(defaults: ["tabsAtSide": isAtSide, "sideWidth": width])
            session.followSettings()
            session.windows.forEach { $0.window.contentView!.layoutSubtreeIfNeeded() }
        }
        let window = session.newWindow(), root = window.root!, strip = window.strip
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        window.go(to: site.appending(path: "article"))
        for path in ["other", "article", "other", "app"] { window.open(URLRequest(url: site.appending(path: path)), from: nil, select: false) }
        await until("pages load") { window.tabs.allSatisfy { !$0.isLoading && $0.url != nil } }
        window.pin(window.tabs[4], true)
        window.pin(window.tabs[4], true)
        root.layoutSubtreeIfNeeded()
        let onTop = window.area.frame
        func item(_ tab: Tab) -> NSRect {
            func find(_ view: NSView) -> TabItem? { (view as? TabItem)?.tab === tab ? view as? TabItem : view.subviews.lazy.compactMap(find).first }
            return find(strip).map { $0.convert($0.bounds, to: strip) } ?? .zero
        }
        func isTidy(_ width: CGFloat) -> Bool {
            let frames = window.tabs.map(item)
            return window.area.frame.minX == Look.gap + width + Look.gap && window.area.frame.minY == 34 && strip.frame.width == width
                && zip(frames, frames.dropFirst()).allSatisfy { !$0.intersects($1) && ($1.minY > $0.minY || $1.minX > $0.minX) }
        }
        set(true)
        expect(isTidy(200), "the tabs are a list at the side \(window.tabs.map(item))")
        expect(item(window.tabs[0]).minY == item(window.tabs[1]).minY && item(window.tabs[2]).height == 30, "the pinned ones are tiles above it")
        await picture(window, "60-side")

        // Moving one by hand
        let moved = window.tabs[2], from = item(moved)
        let press = NSEvent.mouseEvent(with: .leftMouseDown, location: strip.convert(NSPoint(x: from.midX, y: from.midY), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        strip.press(moved, press)
        strip.pull(to: NSPoint(x: from.midX, y: from.midY + 70))
        root.layoutSubtreeIfNeeded()
        expect(window.tabs[4] === moved && item(moved).minY == from.minY + 64, "a tab can be moved down the list \(item(moved)) \(from)")
        strip.pull(to: NSPoint(x: from.midX, y: -50))
        expect(window.tabs[2] === moved, "but not among the pinned ones")
        strip.release()
        root.layoutSubtreeIfNeeded()
        expect(item(moved) == from, "and lands in its place")

        // More than fit
        for _ in 0..<30 { window.newTab(nil) }
        root.layoutSubtreeIfNeeded()
        let last = item(window.selected!)
        expect(last.maxY <= strip.bounds.height && last.minY > strip.bounds.height - 80, "a long list scrolls to the tab that is used \(last) of \(strip.bounds.height)")
        window.select(window.tabs[2])
        root.layoutSubtreeIfNeeded()
        expect(item(window.tabs[2]).minY == from.minY, "and back up")
        expect(item(window.tabs[0]).minY == 0, "while the pinned ones stay")
        window.select(window.tabs[20])
        await picture(window, "61-many")
        set(true, TabStrip.narrow)
        expect(isTidy(TabStrip.narrow), "narrow, it shows only icons")
        await picture(window, "62-narrow")
        set(false)
        expect(window.area.frame == onTop, "the tabs go back to the top")
        await picture(window, "63-top")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    // MARK: Typing

    /// What the address field completes, and what its list offers.
    private func typing() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = session.newWindow(), box = window.omnibox, core = window.profile.core
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        box.isOffline = true
        var editor: NSTextView? { box.field.currentEditor() as? NSTextView }
        func type(_ text: String) { for letter in text { editor?.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0)) } }
        func press(_ key: Selector) { editor?.doCommand(by: key) }
        func start() { window.openLocation(nil); editor?.selectAll(nil); press(#selector(NSResponder.deleteBackward)) }
        var kinds: [Row.Kind] { box.list.rows.map(\.kind) }
        for (url, title, times) in [("https://www.youtube.com/", "YouTube", 3), ("https://www.youtube.com/watch?v=aB", "How to Make a Fog Machine", 2),
                                    ("https://yourgarden.example/beans", "Your Garden: Beans", 1), ("https://github.com/you", "Your Repositories", 4)] {
            for _ in 0..<times { core.recordVisit(url: url, title: title) }
        }
        let host = site.host()! + ":\(site.port!)"
        core.recordVisit(url: site.absoluteString, title: "")
        window.go(to: site.appending(path: "article"))
        let page = window.selected!
        await until("a page is open") { page.title == "Article" && !page.isLoading }
        await until("the history has it") { !core.suggest(text: "article", limit: 1).isEmpty }
        window.newTab(nil)

        type("yo")
        expect(box.field.stringValue == "youtube.com" && editor?.selectedRange() == NSRange(location: 2, length: 9), "the site is completed, and the rest is selected")
        expect(box.hint.stringValue.hasSuffix("YouTube") && box.list.rows.first?.kind == .site, "and named")
        box.suggest(["youtube", "youtube music", "your name", "yoghurt"])
        expect(kinds == [.site, .search, .search, .search, .search, .search, .page, .page, .page], "searches and pages follow \(kinds)")
        await picture(window, "60-typing")
        type("u")
        expect(box.field.stringValue == "youtube.com" && kinds.count(where: { $0 == .search }) == 4, "suggestions that still fit stay until the next ones come")
        press(#selector(NSResponder.deleteBackward))
        expect(box.field.stringValue == "you" && kinds.first == .search, "deleting takes the rest away and does not bring it back")
        press(#selector(NSResponder.moveDown)); press(#selector(NSResponder.moveUp))
        expect(box.field.stringValue == "you", "the arrows lead back to what was typed")

        start()
        type("sdfg")
        box.suggest(["fsdf", "sdfg meaning"])
        expect(box.hint.stringValue.contains("DuckDuckGo") && kinds == [.search, .search, .search], "words are a search, and say so")
        await picture(window, "61-search")
        press(#selector(NSResponder.moveDown))
        expect(box.field.stringValue == "fsdf", "the arrows choose")
        box.suggest(["other", "fsdf"])
        expect(box.list.rows.count == 3, "and new ones may come meanwhile")

        start()
        type("artic")
        expect(kinds == [.search, .tab], "an open tab is offered \(kinds)")
        press(#selector(NSResponder.moveDown)); press(#selector(NSResponder.insertNewline))
        expect(window.selected === page && window.tabs.count == 1, "it is shown, and the empty tab is gone")

        window.newTab(nil)
        type("127")
        expect(box.field.stringValue == host, "the port belongs to the site \(box.field.stringValue)")
        press(#selector(NSResponder.cancelOperation))
        expect(box.field.stringValue == "127" && box.list.isHidden, "Escape keeps only what was typed")
        start()
        type(host + "/oth")
        press(#selector(NSResponder.insertNewline))
        await until("Return opens an address") { window.selected?.url?.path() == "/oth" }

        // As much as a heavy user has, on every key
        for i in 0..<30_000 { core.recordVisit(url: "https://site\(i % 900).example/page/\(i)", title: "Page number \(i) about yellow things") }
        window.newTab(nil)
        var slowest = Duration.zero
        for letter in "yellow things" { slowest = max(slowest, ContinuousClock().measure { type(String(letter)) }) }
        expect(slowest < .milliseconds(16), "a key takes less than a frame with 30,000 pages (\(slowest))")
        window.window.appearance = NSAppearance(named: .aqua)
        start()
        type("you")
        box.suggest(["youtube", "youtube music"])
        await picture(window, "62-light")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    // MARK: The address

    // MARK: The search engine, and quitting

    private func choices() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = windowForClicks().0, box = window.omnibox, app = AppDelegate.shared!
        box.isOffline = true
        app.useForChecks(session)
        func set(_ values: [String: Any]) { UserDefaults.standard.register(defaults: values); Settings.chooseEngine(); session.followSettings() }
        func leads(_ text: String) -> String { window.profile.core.resolve(text: text)?.url ?? "" }
        expect(Settings.engine == "DuckDuckGo" && leads("red kite") == "https://duckduckgo.com/?q=red+kite", "DuckDuckGo is the default")
        for engine in searchEngines() {
            set(["searchEngine": engine.id])
            let ask = window.profile.core.searchSuggestionsUrl(text: "red kite") ?? ""
            expect(Settings.engine == engine.name && leads("red kite").hasSuffix("=red+kite") && ask.hasSuffix("=red+kite"), "\(engine.name) can be chosen")
            expect(box.field.placeholderString == "Search \(engine.name) or type an address", "and the address field says so")
        }
        expect(leads("!w kite").contains("wikipedia") && leads("rossi.nz") == "https://rossi.nz/", "bangs and addresses lead where they did")
        app.openSettings(.search)
        try? await Task.sleep(for: .milliseconds(300))
        await picture(app.panels.window("Settings")!, "87-search")
        set(["searchEngine": "custom", "searchAddress": "https://www.find.example/?find=%s"])
        expect(Settings.engine == "find.example" && leads("red kite") == "https://www.find.example/?find=red+kite", "so can one of the user's own")
        expect(window.profile.core.searchSuggestionsUrl(text: "red") == nil, "which needs no suggestions")
        try? await Task.sleep(for: .milliseconds(500))
        await picture(app.panels.window("Settings")!, "88-search-own")
        set(["searchAddress": "find.example"])
        expect(Settings.engine == "DuckDuckGo", "without a place for the words it can't be used")
        app.openSettings(.general)
        try? await Task.sleep(for: .milliseconds(500))
        await picture(app.panels.window("Settings")!, "89-general")
        app.panels.close("Settings")
        set(["searchEngine": "duckduckgo", "searchAddress": ""])

        // Quitting
        func key(_ kind: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = .command) -> NSEvent {
            NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                             characters: kind == .flagsChanged ? "" : "q", charactersIgnoringModifiers: kind == .flagsChanged ? "" : "q", isARepeat: false, keyCode: kind == .flagsChanged ? 55 : 12)!
        }
        func hold(_ then: NSEvent?) -> (isMeant: Bool, time: Duration) {
            if let then { NSApp.postEvent(then, atStart: false) }
            let start = ContinuousClock.now
            return (HoldToQuit.isMeant(by: key(.keyDown)), ContinuousClock.now - start)
        }
        let tap = hold(key(.keyUp)), slip = hold(key(.flagsChanged, [])), long = hold(nil)
        expect(!tap.isMeant && tap.time < .seconds(0.5), "a short press of ⌘Q does not quit \(tap)")
        expect(!slip.isMeant && slip.time < .seconds(0.5), "nor does letting go of ⌘ \(slip)")
        expect(long.isMeant && long.time > .seconds(HoldToQuit.time - 0.05), "holding it does \(long)")
        for _ in 0..<5 { NSApp.postEvent(key(.keyDown), atStart: false) }
        expect(hold(key(.keyUp)).isMeant == false, "however often the key repeats")
        let sign = NSApp.windows.last { "\(type(of: $0))".contains("HoldSign") && $0.isVisible }
        expect(sign != nil, "a sign says so")
        if let sign { await picture(sign, "86-quit") }
        await until("and goes away") { !NSApp.windows.contains { "\(type(of: $0))".contains("HoldSign") && $0.isVisible } }
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    // MARK: The edges of the page

    private func edges() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = windowForClicks().0, area = window.area
        func set(_ values: [String: Any]) { UserDefaults.standard.register(defaults: values); session.followSettings(); window.window.layoutIfNeeded() }
        var preview: NSView? { window.window.layoutIfNeeded(); return area.subviews.first { "\(type(of: $0))".contains("LinkPreview") } }
        func room() async -> Int { await js(window.selected, "return innerWidth - document.documentElement.clientWidth") as? Int ?? -1 }
        await load("article", "Article", in: window)

        // The scrollbar. Someone without a mouse has one that takes no room.
        let isThere = NSScroller.preferredScrollerStyle == .legacy
        expect(await room() == (isThere ? 13 : 0), "the scrollbar is slim, where it takes room at all \(await room())")
        if #available(macOS 27, *) {
            let own = window.selected?.webView?.effectiveCornerRadii?.bottomRight ?? 0
            expect(own > 0 && own == area.layer?.cornerRadius, "the page knows its corners, so that WebKit keeps the bar out of them \(own)")
        }
        TestSite.files["/bare"] = Data("<title>Bare</title><style>:root{scrollbar-width:none}</style><div style='height:3000px'>Bare".utf8)
        await load("bare", "Bare", in: window)
        expect(await room() == 0, "a page can still do without")
        await load("article", "Article", in: window)

        // Where a link leads
        let link = URL(string: "https://example.com/a/link/that/leads/somewhere")!, long = URL(string: "https://example.com/" + String(repeating: "long-", count: 200))!
        area.pointer = { NSPoint(x: 400, y: 100) }
        area.showLink(link)
        expect(preview.map { $0.frame.minX == 0 && $0.frame.maxY == area.bounds.height } == true, "it says in the corner where a link leads \(preview?.frame ?? .zero)")
        if let label = preview?.subviews.first as? NSTextField { expect(label.cell!.expansionFrame(withFrame: label.bounds, in: label).isEmpty, "all of it") }
        for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            NSApp.appearance = NSAppearance(named: look)
            await picture(window, "96-link-\(name)")
        }
        area.showLink(long)
        expect(preview.map { $0.frame.width <= (area.bounds.width * 0.6).rounded(.up) } == true, "however long its address")
        area.pointer = { NSPoint(x: 40, y: area.bounds.height - 8) }
        area.showLink(link)
        expect(preview?.frame.maxX == area.bounds.width, "and in the other corner, if the link is in this one")
        await picture(window, "97-link-other-side")
        set(["showsLinks": false])
        expect(preview == nil, "the setting takes it away")
        area.showLink(link)
        expect(preview == nil, "for good")
        set(["showsLinks": true])

        // The line around it
        expect(area.layer?.borderWidth == 1, "there is a line around the page")
        set(["showsOutline": false])
        expect(area.layer?.borderWidth == 0, "which the setting takes away")
        await picture(window, "98-no-line")
        set(["showsOutline": true])
        AppDelegate.shared!.useForChecks(session)
        AppDelegate.shared!.openSettings(.appearance)
        try? await Task.sleep(for: .milliseconds(300))
        await picture(AppDelegate.shared!.panels.window("Settings")!, "99-appearance")
        AppDelegate.shared!.panels.close("Settings")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    /// The address of a page: at rest, after a click, and after another one into it.
    private func address() async {
        defer { try? FileManager.default.removeItem(at: folder); BrowserWindow.clipboard.releaseGlobally() }
        let (window, board) = windowForClicks(), box = window.omnibox, field = box.field
        box.isOffline = true
        await load("article", "Article", in: window)
        let address = "https://www.youtube.com/shorts/v_VavZhoPW4", short = "youtube.com/shorts/v_VavZhoPW4"
        // The page behind it says its own address whenever something about it changes, so nothing may be going on any more.
        await until("the page has finished") { window.selected?.isLoading == false && window.selected?.isReady == true }
        try? await Task.sleep(for: .seconds(1))
        box.show(URL(string: address)!)
        var editor: AddressEditor? { field.currentEditor() as? AddressEditor }
        var selection: NSRange { editor?.selectedRange() ?? NSRange(location: NSNotFound, length: 0) }
        var hasRing: Bool { window.window.layoutIfNeeded(); return (field.superview as! AddressBox).hasRing }
        func place(_ text: String) -> NSPoint {
            let width = (text as NSString).size(withAttributes: [.font: field.font!]).width
            return field.convert(NSPoint(x: 2 + width, y: field.bounds.midY), to: nil)
        }
        func event(_ kind: NSEvent.EventType, _ at: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        /// Presses the button down there, and lets it go at the last place.
        func click(_ from: NSPoint, _ way: NSPoint...) {
            for at in way { window.window.postEvent(event(.leftMouseDragged, at), atStart: false) }
            window.window.postEvent(event(.leftMouseUp, way.last ?? from), atStart: false)
            let under = window.window.contentView!.superview!.hitTest(from)
            under?.mouseDown(with: event(.leftMouseDown, from))
        }
        func leave() { window.window.makeFirstResponder(window.selected?.webView); box.show(URL(string: address)!) }
        func color(_ i: Int) -> NSColor? { (editor?.textStorage ?? field.attributedStringValue).attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor }
        let bright = NSColor.labelColor, dim = NSColor.secondaryLabelColor

        expect(field.stringValue == short && color(0) == bright && color(12) == dim, "at rest it is short, and the site stands out")
        expect(!hasRing, "without a ring")
        await picture(window, "90-address")
        let middle = place("youtube.com/sho")
        click(middle)
        expect(field.stringValue == short && selection == NSRange(location: 0, length: short.count), "a click selects all of it, as it is \(field.stringValue) \(selection)")
        expect(hasRing && !box.isTyping && box.sign.isHidden, "with a ring, and the button of the site stays")
        await picture(window, "91-address-clicked")
        board.clearContents()
        expect(editor?.writeSelection(to: board, types: [.string]) == true && board.string(forType: .string) == address, "copying it copies the whole address")
        click(middle)
        expect(field.stringValue == address && selection == NSRange(location: 27, length: 0), "a click into it shows the whole address, with the insertion point where it was \(field.stringValue) \(selection)")
        expect(color(0) == dim && color(8) == bright && color(22) == bright && color(23) == dim && box.sign.isHidden, "with the site standing out")
        await picture(window, "92-address-whole")
        click(place("https://www.you"), place("https://www.youtube"))
        expect(selection == NSRange(location: 15, length: 4), "a part can be selected \(selection)")
        let kinds = editor?.writablePasteboardTypes ?? []
        board.declareTypes(kinds, owner: nil)
        expect(editor?.writeSelection(to: board, types: kinds) == true && board.string(forType: .string) == "tube", "and copied alone \(board.string(forType: .string) ?? "nothing") \(kinds.map(\.rawValue))")
        editor?.setSelectedRange(NSRange(location: address.count, length: 0))
        editor?.doCommand(by: #selector(NSResponder.deleteBackward))
        expect(field.stringValue == String(address.dropLast()) && box.isTyping, "deleting deletes")
        window.window.layoutIfNeeded()
        expect(!box.sign.isHidden, "and what Return would do takes the place of the site")
        leave()
        expect(field.stringValue == short && !hasRing, "leaving brings the page's address back")

        click(place("you"), place("yout"), place("youtube"))
        expect(field.stringValue == address && selection == NSRange(location: 15, length: 4), "pulling at once selects a part \(field.stringValue) \(selection)")
        leave()
        for (key, at) in [(#selector(NSResponder.moveLeft), 0), (#selector(NSResponder.moveRight), address.count), (#selector(NSResponder.moveToBeginningOfLine), 0), (#selector(NSResponder.moveToEndOfLine), address.count)] {
            window.openLocation(nil)
            editor?.doCommand(by: key)
            expect(field.stringValue == address && selection == NSRange(location: at, length: 0), "\(key) shows the whole address and goes to \(at) \(selection)")
            leave()
        }
        // Below the line of text, but still on the field
        click(NSPoint(x: middle.x, y: middle.y - 12))
        expect(selection.length == short.count, "all of the field can be clicked")
        editor?.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0))
        expect(field.stringValue.hasPrefix("y") && box.isTyping, "typing replaces it")
        leave()

        // Not what is shown, which has no protocol
        box.show(URL(string: "http://a.example/%E6%9D%B1?q=1")!)
        expect(field.stringValue == "a.example/東?q=1" && box.site.width > 0, "letters can be read, and a page without encryption says so \(field.stringValue)")
        var went: URL?
        let go = box.onGo
        box.onGo = { url, _ in went = url }
        window.openLocation(nil)
        expect(box.site.width > 0, "also after a click")
        editor?.doCommand(by: #selector(NSResponder.insertNewline))
        expect(went?.absoluteString == "http://a.example/%E6%9D%B1?q=1", "Return opens the very same page \(went?.absoluteString ?? "")")
        box.onGo = go
        leave()
        box.show(URL(string: "https://a.example/" + String(repeating: "long-", count: 80))!)
        await picture(window, "93-address-long")
        window.window.appearance = NSAppearance(named: .aqua)
        box.show(URL(string: address)!)
        await picture(window, "94-address-light")
        box.show(URL(string: "https://www.example.com/")!)
        expect(field.stringValue == "example.com", "a site alone is only its name")
        window.newTab(nil)
        expect(field.stringValue.isEmpty && hasRing && !box.field.isUntouched, "a new tab has none")
        await picture(window, "95-address-new-tab")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    // MARK: Importing

    /// From a made-up library, never from the browsers on this Mac.
    private func importing() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = folder.appending(path: "Library"), chrome = library.appending(path: "Application Support/Google/Chrome"), safari = library.appending(path: "Safari")
        func write(_ text: String, _ file: URL) {
            try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! Data(text.utf8).write(to: file)
        }
        func database(_ file: URL, _ sql: String) {
            let process = try! Process.run(URL(filePath: "/usr/bin/sqlite3"), arguments: [file.path, sql])
            process.waitUntilExit()
        }
        write(#"{"profile":{"info_cache":{"Default":{"name":"Me"},"Profile 1":{"name":"Work"}}}}"#, chrome.appending(path: "Local State"))
        write(#"{"roots":{"bookmark_bar":{"children":[{"name":"Kites","url":"https://a.nz/kites","date_added":"13400000001000000"},{"name":"Script","url":"javascript:1"}]}}}"#, chrome.appending(path: "Default/Bookmarks"))
        write("{}", chrome.appending(path: "Profile 1/Bookmarks"))
        database(chrome.appending(path: "Default/History"), """
        CREATE TABLE urls (url, title, visit_count, last_visit_time, hidden);
        INSERT INTO urls VALUES ('https://a.nz/hawks', 'Hawks', 3, 13400000001000000, 0), ('https://a.nz/owls', 'Owls', 1, 13400000001000000, 0), ('chrome://settings', '', 1, 1, 0);
        """)
        write("", safari.appending(path: "x"))
        database(safari.appending(path: "History.db"), """
        CREATE TABLE history_items (id INTEGER PRIMARY KEY, url, visit_count); CREATE TABLE history_visits (history_item, visit_time, title);
        INSERT INTO history_items VALUES (1, 'https://a.nz/terns', 2); INSERT INTO history_visits VALUES (1, 700000000.5, 'Terns');
        """)
        let leaf = { (url: String, title: String) -> [String: Any] in ["URLString": url, "URIDictionary": ["title": title]] }
        let birds: [String: Any] = ["Title": "Birds", "Children": [leaf("https://b.nz/4", "Four"), ["Title": "Large", "Children": [leaf("https://b.nz/5", "Five")]]]]
        let marks: [String: Any] = ["Children": [["Title": "BookmarksBar", "Children": [leaf("https://b.nz/1", "One"), birds, leaf("https://b.nz/2", "Two")]],
                                                 ["Title": "com.apple.ReadingList", "Children": [leaf("https://b.nz/3", "Later")]]]]
        try! PropertyListSerialization.data(fromPropertyList: marks, format: .binary, options: 0).write(to: safari.appending(path: "Bookmarks.plist"))
        let container = library.appending(path: "Containers/com.apple.Safari/Data/Library"), page = site.appending(path: "article").absoluteString
        write("", container.appending(path: "Safari/x"))
        database(container.appending(path: "Safari/SafariTabs.db"), """
        CREATE TABLE bookmarks (id INTEGER PRIMARY KEY, special_id DEFAULT 0, parent, type, subtype DEFAULT 0, title, url, order_index DEFAULT 0, external_uuid, server_id, hidden DEFAULT 0, deleted DEFAULT 0);
        CREATE TABLE windows (id INTEGER PRIMARY KEY, local_tab_group_id, private_tab_group_id, date_closed, is_last_session DEFAULT 0);
        INSERT INTO bookmarks (id, parent, type, title) VALUES (1, 0, 1, 'Local'), (2, 0, 1, 'Private'), (3, 0, 1, 'Trip'), (4, 0, 1, 'pinned');
        INSERT INTO windows VALUES (1, 1, 2, NULL, 0);
        INSERT INTO bookmarks (parent, type, title, url) VALUES (1, 0, 'Article', '\(page)'), (1, 0, 'Asleep', 'https://b.nz/asleep'), (2, 0, 'Hidden', 'https://private.nz/'),
            (3, 0, 'Ferry', 'https://b.nz/ferry'), (4, 0, 'Pinned', 'https://b.nz/pinned');
        """)
        let icons = safari.appending(path: "Favicon Cache")
        let bird = NSImage(systemSymbolName: "bird.fill", accessibilityDescription: nil)!
        write("", icons.appending(path: "favicons/x"))
        try! NSBitmapImageRep(data: bird.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: icons.appending(path: "favicons/" + Insecure.MD5.hash(data: Data("ICON".utf8)).map { String(format: "%02X", $0) }.joined()))
        database(icons.appending(path: "favicons.db"), """
        CREATE TABLE page_url (url, uuid); CREATE TABLE icon_info (uuid, url, timestamp, width, height);
        INSERT INTO page_url VALUES ('https://b.nz/1', 'ICON'); INSERT INTO icon_info VALUES ('ICON', '', 1, 32, 32);
        """)
        write("", container.appending(path: "Cookies/x"))
        try! Self.cookieFile([(site.host()!, "plain", "1", 0), (site.host()!, "closed", "2", 4), (".b.nz", "safe", "3", 5 | 0x38)]).write(to: container.appending(path: "Cookies/Cookies.binarycookies"))

        let window = session.newWindow(), core = window.profile.core, all = OtherBrowser.all(in: library)
        expect(all.map(\.name) == ["Google Chrome – Me", "Google Chrome – Work", "Safari"], "the browsers and their profiles are found \(all.map(\.name))")
        func bring(_ one: OtherBrowser) async throws -> Arrived { try await one.bring(.init(), into: core, icons: window.profile.icons.folder) }
        var new = try? await bring(all[0])
        expect(new?.bookmarks == 1 && new?.pages == 2, "Chrome's bookmarks and history arrive")
        expect(core.suggest(text: "hawk", limit: 3).first?.url == "https://a.nz/hawks" && core.isBookmarked(url: "https://a.nz/kites"), "and are suggested")
        new = try? await bring(all[0])
        expect(new?.bookmarks == 0 && new?.pages == 0, "a second time adds nothing")
        // As version 0.3.0 has brought it over, without its folder.
        core.saveBookmark(url: "https://b.nz/4", title: "Four")
        new = try? await bring(all[2])
        expect(new?.bookmarks == 5 && new?.pages == 1 && new?.missed.isEmpty == true, "Safari's arrive \(String(describing: new?.bookmarks)) \(String(describing: new?.missed))")
        let marks2 = core.bookmarks().filter { $0.url.hasPrefix("https://b.nz") }
        expect(marks2.map(\.title) == ["One", "Four", "Five", "Two", "Later", "Ferry"], "in their order \(marks2.map(\.title))")
        expect(marks2.map(\.folder) == ["", "Birds", "Birds\nLarge", "", "Reading List", "Tab Groups\nTrip"], "and folders \(marks2.map(\.folder))")
        expect(new?.windows.map { $0.tabs.map(\.title) } == [["Pinned", "Article", "Asleep"]], "the open tabs are found, but nothing private")
        expect(new?.cookies.count == 3, "and the cookies")
        window.profile.icons.lookAgain()
        expect(window.profile.icons.icon(for: URL(string: "https://b.nz/")) != nil, "sites have their icons")
        let protected = safari.appending(path: "Bookmarks.plist")
        try! FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: protected.path)
        do { _ = try await bring(all[2]); expect(false, "a protected file is told apart") } catch ImportError.NotAllowed { expect(true, "a protected file is told apart") } catch { expect(false, "a protected file is told apart \(error)") }

        let app = AppDelegate.shared!
        app.useForChecks(session)
        _ = try! session.profiles.add("Work")
        app.openImport(from: [all[2]])
        let panel = app.panels.window("Import")!
        await picture(panel, "50-import")
        // Return presses the button. Safari may not be read any more.
        func press() {
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            _ = panel.performKeyEquivalent(with: key)
        }
        press()
        try? await Task.sleep(for: .milliseconds(500))
        await picture(panel, "51-not-allowed")
        try! FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: protected.path)
        core.forgetBookmark(url: "https://b.nz/1", folder: nil)
        press()
        await until("the window imports, too") { core.isBookmarked(url: "https://b.nz/1") && session.windows.count == 2 }
        let brought = session.windows.last!
        expect(brought.tabs.map(\.title) == ["Pinned", "Article", "Asleep"] && brought.tabs.map(\.isPinned) == [true, false, false], "the tabs are open")
        expect(brought.tabs.map(\.isAsleep) == [true, false, true] || brought.selected?.title == "Article", "only one of them is loaded")
        await until("its page is there") { brought.selected?.isReady == true && brought.selected?.isLoading == false && brought.selected?.url?.absoluteString == page }
        let seen = try? await brought.selected?.webView?.evaluateJavaScript("document.cookie") as? String
        expect(seen == "plain=1", "it has its cookies, without those that scripts must not see \(seen ?? "")")
        let kept = await window.profile.store.httpCookieStore.allCookies()
        expect(kept.contains { $0.name == "closed" && $0.isHTTPOnly } && kept.contains { $0.name == "safe" && $0.isSecure && $0.sameSitePolicy == .sameSiteStrict }, "which are there, too")
        expect(session.open([TabGroup(name: "", tabs: [OtherTab(url: page, title: "", pinned: false)])], in: session.current).tabs == 0, "what is open already does not come again")
        await picture(panel, "52-done")
        app.panels.close("Import")
        app.showBookmarks(nil)
        await picture(app.panels.window(String(localized: "Bookmarks"))!, "53-bookmarks")
        app.panels.close(String(localized: "Bookmarks"))
        let items = window.bookmarkItems.dropFirst()
        expect(items.prefix(3).map(\.title) == ["Birds", "Reading List", "Tab Groups"], "the menu has the folders \(items.map(\.title))")
        let folder = items.first?.submenu
        folder.map { $0.delegate?.menuNeedsUpdate?($0) }
        expect(folder?.items.map(\.title) == ["Large", "Four"], "with what is in them \(folder?.items.map(\.title) ?? [])")
        app.openSettings(.general)
        await picture(app.panels.window("Settings")!, "54-general")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    /// In the format Safari and WebKit keep them. The flags: 1 is only sent encrypted, 4 is hidden from scripts, then who may send it.
    private static func cookieFile(_ cookies: [(domain: String, name: String, value: String, flags: UInt32)]) -> Data {
        func little(_ numbers: [Int]) -> Data { numbers.reduce(into: Data()) { data, n in withUnsafeBytes(of: UInt32(n).littleEndian) { data.append(contentsOf: $0) } } }
        func big(_ numbers: [Int]) -> Data { numbers.reduce(into: Data()) { data, n in withUnsafeBytes(of: UInt32(n).bigEndian) { data.append(contentsOf: $0) } } }
        let all = cookies.map { one -> Data in
            var texts = Data(), places: [Int] = []
            for text in [one.domain, one.name, "/", one.value] { places.append(56 + texts.count); texts += Data(text.utf8) + [0] }
            var times = Data()
            for time in [Date.now.timeIntervalSinceReferenceDate + 86_400, 1] { withUnsafeBytes(of: time.bitPattern.littleEndian) { times.append(contentsOf: $0) } }
            return little([56 + texts.count, 0, Int(one.flags), 0] + places + [0, 0]) + times + texts
        }
        var at = 12 + all.count * 4
        let places = all.map { one in defer { at += one.count }; return at }
        let page = Data([0, 0, 1, 0]) + little([all.count] + places + [0]) + all.reduce(Data(), +)
        return Data("cook".utf8) + big([1, page.count]) + page
    }

    // MARK: Extensions

    /// A small extension that says what it sees. Pages ask it to do something with an event.
    private static let sample = [
        "manifest.json": """
        {"manifest_version": 3, "name": "Checker", "version": "1.2", "permissions": ["tabs", "storage", "declarativeNetRequest"], "host_permissions": ["*://127.0.0.1/*"],
         "background": {"service_worker": "background.js"}, "content_scripts": [{"matches": ["*://127.0.0.1/*"], "js": ["content.js"]}],
         "action": {"default_popup": "popup.html", "default_title": "Checker"}, "options_ui": {"page": "options.html", "open_in_tab": true},
         "declarative_net_request": {"rule_resources": [{"id": "rules", "enabled": true, "path": "rules.json"}]}}
        """,
        "rules.json": #"[{"id": 1, "action": {"type": "block"}, "condition": {"urlFilter": "/app", "resourceTypes": ["xmlhttprequest"]}}]"#,
        "content.js": """
        document.documentElement.dataset.seen = 'yes'
        addEventListener('ask', async e => { document.documentElement.dataset.answer = JSON.stringify(await browser.runtime.sendMessage(e.detail)) })
        """,
        "background.js": """
        let events = []
        for (const name of ['onCreated', 'onRemoved', 'onActivated', 'onMoved', 'onUpdated']) browser.tabs[name].addListener(() => { if (!events.includes(name)) events.push(name) })
        const does = {
          tabs: async () => (await browser.tabs.query({})).map(t => [t.index, t.title, t.active, t.pinned]),
          events: async () => events.sort(),
          create: async ([, url]) => (await browser.tabs.create({url, active: false})).index,
          badge: async ([, text]) => { await browser.action.setBadgeText({text}); return text },
          options: async () => { await browser.runtime.openOptionsPage(); return 1 },
          keep: async ([, value]) => { await browser.storage.local.set({value}); return (await browser.storage.local.get('value')).value },
          kept: async () => (await browser.storage.local.get('value')).value ?? 'lost',
        }
        browser.runtime.onMessage.addListener((m, _, reply) => { does[m[0]](m).then(reply, e => reply(String(e))); return true })
        """,
        "popup.html": "<body style='width:240px;height:120px;font:14px system-ui;margin:16px'>The popup of the checker",
        "options.html": "<title>Checker Options</title><body style='font:20px system-ui;margin:40px'>Options",
    ]

    /// Run twice with the same CHECK_PROFILE, a UUID, and the second start must find what the first one saved. Then once
    /// more with CHECK_REMOVE, which deletes that profile.
    private func keptExtensions() async {
        guard let id = Self.keptProfile, let uuid = UUID(uuidString: id) else { return expect(false, "CHECK_PROFILE is a UUID") }
        let path = folder.appending(path: "Checker"), isFirst = !FileManager.default.fileExists(atPath: path.path)
        if ProcessInfo.processInfo.environment["CHECK_REMOVE"] != nil {
            defer { try? FileManager.default.removeItem(at: folder) }
            // WebKit crashes if this is the first thing it is asked.
            _ = WKWebView()
            try? await WKWebsiteDataStore.remove(forIdentifier: uuid)
            let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            try? FileManager.default.removeItem(at: library.appending(path: "WebKit/\(Bundle.main.bundleIdentifier!)/WebExtensions/\(id)"))
            return print("removed")
        }
        try! FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        for (name, text) in Self.sample { try! Data(text.utf8).write(to: path.appending(path: name)) }
        let window = session.newWindow(), all = window.profile.extensions!
        if isFirst { await all.add(path.path, name: "Checker") }
        // Right away, as when windows come back after a start.
        window.go(to: site.appending(path: "article"))
        let tab = window.selected!
        await until("a page loads") { tab.title == "Article" && !tab.isLoading }
        expect(all.running.count == 1, "the extension runs \(all.troubles)")
        expect(await js(tab, "return document.documentElement.dataset.seen") as? String == "yes", "in the first page, too")
        let answer = isFirst ? await ask(tab, "keep", "still here") : await ask(tab, "kept")
        expect(answer == "\"still here\"", isFirst ? "it saves something" : "it still has what it saved before the restart \(answer)")
        await all.restart(all.known[0].id)
        tab.reload()
        await until("it runs again after being restarted") { await js(tab, "return document.documentElement.dataset.seen") as? String == "yes" && !tab.isLoading }
        let still = await ask(tab, "kept")
        expect(still == "\"still here\"", "with what it has saved \(still)")
        // Written a moment later.
        try? await Task.sleep(for: .seconds(1))
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }
    private static let keptProfile = ProcessInfo.processInfo.environment["CHECK_PROFILE"]

    private func ask(_ tab: Tab, _ what: String...) async -> String {
        func js(_ script: String) async -> Any? { await self.js(tab, script) }
        _ = await js("delete document.documentElement.dataset.answer; dispatchEvent(new CustomEvent('ask', {detail: \(what)}))")
        for _ in 0..<150 {
            if let answer = await js("return document.documentElement.dataset.answer") as? String { return answer }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return "nothing"
    }

    private func extensions() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "Checker")
        try! FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        for (name, text) in Self.sample { try! Data(text.utf8).write(to: path.appending(path: name)) }
        let window = session.newWindow(), all = window.profile.extensions!
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        window.go(to: site.appending(path: "article"))
        let tab = window.selected!
        await until("a page loads") { tab.title == "Article" && !tab.isLoading }
        expect(await js(tab, "return (await fetch('/app')).status") as? Int == 200, "nothing is blocked without extensions")

        // Turning on
        Task { await all.add(path.path, in: window.window) }
        await until("it asks first") { window.window.attachedSheet != nil }
        if let sheet = window.window.attachedSheet {
            await picture(sheet, "20-ask")
            expect(all.known.isEmpty, "and is not on before the answer")
            window.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        }
        try? await Task.sleep(for: .milliseconds(300))
        expect(all.known.isEmpty, "saying no leaves it off")
        Task { await all.add(path.path, in: window.window) }
        await until("it asks again") { window.window.attachedSheet != nil }
        if let sheet = window.window.attachedSheet { window.window.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        await until("saying yes turns it on") { all.running.count == 1 }
        let id = all.known.first?.id ?? ""
        expect(all.troubles.isEmpty, "without trouble \(all.troubles)")

        // Pages
        await until("it runs in pages that are already open") { await js(tab, "return document.documentElement.dataset.seen") as? String == "yes" }
        _ = await js(tab, "window.old = true")
        tab.reload()
        await until("the page loads again") { await js(tab, "return window.old ? 0 : 1") as? Int == 1 && !tab.isLoading }
        await until("it runs in new pages") { await js(tab, "return document.documentElement.dataset.seen") as? String == "yes" }
        await until("it blocks what its rules say") { await js(tab, "try { await fetch('/app'); return 'open' } catch { return 'blocked' }") as? String == "blocked" }
        let kept = await ask(tab, "keep", "a")
        expect(kept == "\"a\"", "it can save something \(kept)")

        // Tabs
        expect(await ask(tab, "tabs") == #"[[0,"Article",true,false]]"#, "it sees the tab")
        expect(await ask(tab, "create", site.appending(path: "other").absoluteString) == "1", "it opens a tab")
        await until("which loads behind this one") { window.tabs.count == 2 && window.tabs[1].title == "Other" && window.selected === tab }
        window.pin(window.tabs[1], true)
        await until("it sees tabs move and be pinned") { await ask(tab, "tabs") == #"[[0,"Other",false,true],[1,"Article",true,false]]"# }
        window.select(window.tabs[0])
        window.select(tab)
        window.close(window.tabs[0])
        await until("and is told of everything") { await ask(tab, "events") == #"["onActivated","onCreated","onMoved","onRemoved","onUpdated"]"# }

        // The toolbar
        let button = window.button(for: id) as? ExtensionButton
        expect(button != nil && button?.toolTip == "Checker", "it has a button in the toolbar")
        _ = await ask(tab, "badge", "12")
        await until("with a badge") { button?.badge == "12" }
        let action = all.running[id]?.action(for: tab)
        await picture(window, "21-extension")
        button?.performClick(nil)
        await until("a click opens its popup") { action?.popupPopover?.isShown == true }
        if let popup = action?.popupPopover?.contentViewController?.view.window { await picture(popup, "22-popup") }
        _ = await ask(tab, "badge", "13")
        await until("the badge changes while it is open") { button?.badge == "13" }
        expect(action?.popupPopover?.isShown == true && window.button(for: id) === button, "and the popup stays")
        let start = ProcessInfo.processInfo.systemUptime
        button?.performClick(nil)
        await until("a second click closes it") { action?.popupPopover?.isShown != true }
        expect(all.closePopup(of: id, since: start), "a click whose press closed it does not open it again")
        button?.performClick(nil)
        await until("but the next one does") { action?.popupPopover?.isShown == true }
        action?.closePopup()
        print("      ", names(window.extensionsMenu()).joined(separator: " | "))
        expect(dead(window.extensionsMenu()).isEmpty && names(window.extensionsMenu()).first == "Checker", "the puzzle piece lists it")
        guard let row = window.extensionsMenu().items.first?.view as? ExtensionRow else { return expect(false, "its line has buttons") }
        row.pin.performClick(nil)
        expect(!(window.button(for: id) is ExtensionButton) && row.pin.toolTip == "Show in Toolbar", "its button can be hidden from there")
        choose("Checker", in: window.extensionsMenu())
        await until("then its popup hangs on the puzzle piece") { action?.popupPopover?.isShown == true }
        action?.closePopup()
        row.pin.performClick(nil)
        expect(window.button(for: id) is ExtensionButton && row.pin.toolTip == "Remove from Toolbar", "and shown again")
        let shelf = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 280, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
        shelf.isReleasedWhenClosed = false
        for (i, isLit) in [false, true].enumerated() {
            let menu = window.extensionsMenu()
            guard let one = menu.items.first?.view as? ExtensionRow else { continue }
            // A menu moves its views.
            menu.items[0].view = nil
            (one.frame, one.isLit) = (NSRect(x: 0, y: 48 - 40 * CGFloat(i), width: 280, height: 30), isLit)
            shelf.contentView!.addSubview(one)
        }
        shelf.orderBack(nil)
        await picture(shelf, "25-rows")
        shelf.close()
        row.options.performClick(nil)
        await until("its line leads to its options") { window.selected?.title == "Checker Options" }
        window.close(window.selected!)
        window.select(tab)

        // Restarting
        let own = window.menu(forExtension: id)
        print("      ", names(own).joined(separator: " | "))
        expect(dead(own).isEmpty && names(own).contains("Options…") && names(own).contains("Restart Extension"), "a right click on its button has a menu of its own")
        let before = all.running[id], place = window.button(for: id)
        choose("Restart Extension", in: own)
        await until("it can be restarted") { all.restarting.isEmpty && all.running[id] != nil && all.running[id] !== before }
        expect(window.button(for: id) === place && (place as? ExtensionButton)?.isEnabled == true, "and its button keeps its place")
        tab.reload()
        await until("then it runs in pages") { await js(tab, "return document.documentElement.dataset.seen") as? String == "yes" && !tab.isLoading }

        // Its own pages
        _ = await ask(tab, "options")
        await until("its options open in a tab") { window.selected?.title == "Checker Options" }
        let options = window.selected!
        await picture(window, "23-options")
        window.go(to: site.appending(path: "article"))
        await until("from there a page still loads") { options.title == "Article" && !options.isLoading }
        await until("and it runs in it") { await js(options, "return document.documentElement.dataset.seen") as? String == "yes" }
        options.goBack()
        window.close(options)

        // Private windows
        let hidden = session.newWindow(isPrivate: true)
        hidden.go(to: site.appending(path: "article"))
        await until("a private window loads a page") { hidden.selected?.title == "Article" && hidden.selected?.isLoading == false }
        expect(await js(hidden.selected, "return document.documentElement.dataset.seen ?? 'no'") as? String == "no", "without the extension")
        expect(!(await ask(tab, "tabs")).contains(",[1"), "which doesn't see the private tab")
        hidden.window.close()

        // The next start
        let next = Extensions(id: nil, store: .nonPersistent(), file: folder.appending(path: "Extensions/.json"))
        await next.ready()
        expect(next.running.count == 1 && next.running[id]?.baseURL == all.running[id]?.baseURL, "it is on after the next start, with the same address")

        let app = AppDelegate.shared!
        app.useForChecks(session)
        app.showExtensions(nil)
        let settings = app.panels.window("Settings")
        expect(settings?.isVisible == true && settings?.title == "Extensions", "the settings open at the extensions")
        try? await Task.sleep(for: .milliseconds(300))
        await picture(settings!, "24-extensions")
        app.panels.close("Settings")

        // Turning off
        all.turnOff(id)
        expect(all.running.isEmpty && !(window.button(for: id) is ExtensionButton), "off, it is gone from the toolbar")
        tab.reload()
        await until("and from pages") { await js(tab, "try { return document.documentElement.dataset.seen ?? (await fetch('/app')).status } catch { return 'blocked' }") as? Int == 200 }
        await all.turnOn(id)
        await all.remove(id)
        expect(all.known.isEmpty && all.running.isEmpty, "it can be removed")
        await all.add(folder.appending(path: "nothing").path, name: "Nothing")
        expect(all.troubles.count == 1 && all.running.isEmpty, "one that is missing says why \(all.troubles.values.first ?? "")")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    /// Those made for Safari on this Mac, with nothing kept. By hand only, because they talk to the internet.
    private func installedExtensions() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = session.newWindow(), all = window.profile.extensions!
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        let found = Extensions.installed()
        for one in found { print("      ", one.name, "|", one.id) }
        for one in found where one.id.hasPrefix("me.proton.pass.") || one.id.contains("uBlock-Origin-Lite") {
            let start = ContinuousClock.now
            await all.add(one.path, name: one.name)
            expect(all.running[one.id] != nil, "\(one.name) runs after \(ContinuousClock.now - start) \(all.troubles[one.id] ?? "")")
        }
        window.go(to: site.appending(path: "article"))
        let tab = window.selected!
        await until("a page loads") { tab.title == "Article" && !tab.isLoading }
        // Some addresses get an empty stand-in instead of an error, so there are several here.
        let start = ContinuousClock.now
        var open = ["https://googleads.g.doubleclick.net/pagead/id", "https://secure.adnxs.com/seg", "https://static.criteo.net/js/ld/ld.js", "https://sb.scorecardresearch.com/beacon.js"]
        while open.count > 1, ContinuousClock.now - start < .seconds(30) {
            for url in open where await js(tab, "try { await fetch('\(url)', {mode: 'no-cors', cache: 'no-store'}); return 0 } catch { return 1 }") as? Int == 1 {
                print("       blocked after \(ContinuousClock.now - start):", url)
                open.removeAll { $0 == url }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        expect(open.count <= 1, "ads are blocked, not \(open)")
        for one in all.known {
            let action = all.running[one.id]?.action(for: tab)
            (window.button(for: one.id) as? ExtensionButton)?.performClick(nil)
            await until("the popup of \(one.name) opens") { action?.popupPopover?.isShown == true }
            try? await Task.sleep(for: .seconds(3))
            expect(action?.popupPopover?.isShown == true, "and stays open")
            if let popup = action?.popupPopover?.contentViewController?.view.window { await picture(popup, "30-\(one.id.prefix(12))") }
            action?.closePopup()
        }
        await picture(window, "31-installed")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    /// Real pages in a window, light and dark. By hand only, because it talks to the internet.
    private func picturesForReadme() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = session.newWindow()
        window.window.setContentSize(NSSize(width: 1280, height: 800))
        let bird = "https://en.wikipedia.org/wiki/Common_kestrel", pages = [bird, "https://webkit.org/", "https://www.rust-lang.org/", "https://duckduckgo.com/about"]
        for (i, page) in pages.enumerated() {
            if i > 0 { window.newTab(nil) }
            window.go(to: URL(string: page)!)
            let tab = window.selected!
            await until("\(page) loads") { !tab.isLoading && !tab.title.isEmpty }
        }
        window.select(window.tabs[0])
        for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            NSApp.appearance = NSAppearance(named: look)
            window.go(to: URL(string: bird + (name == "dark" ? "?vectornightmode=1" : ""))!)
            try? await Task.sleep(for: .seconds(2))
            _ = await js(window.selected, "document.querySelector('#centralNotice')?.remove()")
            await picture(window, name)
        }
    }

    // MARK: Movement

    /// What the strip shows, down to its layers.
    private struct Seen {
        let window: BrowserWindow
        var root: RootView { window.root! }
        var strip: TabStrip { window.strip }
        static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        private static func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.mask.map { [$0] } ?? []) + (layer.sublayers ?? []).flatMap(layers) }
        var items: [TabItem] { Self.views(strip).compactMap { $0 as? TabItem } }
        func item(_ tab: Tab?) -> TabItem { items.first { $0.tab === tab && !$0.isLeaving }! }
        var plus: NSView { Self.views(strip).first { $0 is StripButton && !($0.superview is TabItem) }! }
        var moving: [String] { Self.layers(strip.layer!).flatMap { $0.animationKeys() ?? [] } }
        func ring(_ tab: Tab?) -> CAShapeLayer? { item(tab).layer!.sublayers!.lazy.compactMap { $0 as? CAShapeLayer }.first }
        func icon(_ tab: Tab?) -> CALayer { Self.views(item(tab)).first { $0 is NSImageView }!.layer! }
        /// What AppKit does at the end of every turn of the run loop.
        func settle() { root.layoutSubtreeIfNeeded(); CATransaction.flush() }
        /// Waits until nothing moves, and says how long that took.
        @discardableResult func calm() async -> Double {
            let start = CACurrentMediaTime()
            while !moving.isEmpty || items.contains(where: \.isLeaving), CACurrentMediaTime() - start < 3 { await rest(0.01) }
            return CACurrentMediaTime() - start
        }
        func rest(_ time: Double = 0.3) async { try? await Task.sleep(for: .seconds(time)) }
    }
    /// Stops the clock of the strip, makes the change, then shows it this much later.
    private func still(_ see: Seen, _ name: String, at time: Double = 0.06, isTidy: Bool = true, _ change: () -> Void) async {
        let layer = see.strip.layer!, now = layer.convertTime(CACurrentMediaTime(), from: nil)
        (layer.speed, layer.timeOffset) = (0, now)
        see.settle()
        change()
        see.settle()
        layer.timeOffset = now + time
        CATransaction.flush()
        let tabs = see.items.filter { !$0.isLeaving }.map { $0.layer!.presentation()!.frame }
        expect(zip(tabs, tabs.dropFirst()).allSatisfy { !$0.insetBy(dx: 0.5, dy: 3).intersects($1.insetBy(dx: 0.5, dy: 3)) } || !isTidy, "\(name): the tabs do not overlap on the way")
        await picture(see.window, name)
        (layer.speed, layer.timeOffset) = (1, 0)
        see.settle()
        await see.rest()
    }

    private func motion() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        Motion.chosen = .all
        let window = session.newWindow(), see = Seen(window: window), root = see.root, strip = see.strip, plus = see.plus
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        func middle(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        strip.isDim = false
        see.settle()
        await see.rest()

        // A new tab
        for _ in 0..<2 { window.newTab(nil); see.settle() }
        await see.calm()
        expect(see.moving.isEmpty, "nothing moves when nothing happens \(see.moving)")
        let old = plus.frame
        // Slower, so that a busy Mac does not miss it.
        strip.layer!.speed = 0.1
        window.newTab(nil)
        expect(window.window.firstResponder === window.omnibox.field.currentEditor(), "a new tab leaves the address field ready for typing")
        see.settle()
        let new = see.item(window.selected)
        expect(new.frame.minX == old.minX && plus.frame.minX == new.frame.maxX + Look.gap && new.frame.width == 217, "it is at its place at once \(new.frame) \(plus.frame)")
        expect(strip.hitTest(root.convert(NSPoint(x: 0, y: 0), from: strip).applying(.init(translationX: new.frame.midX, y: new.frame.midY))) != nil, "and can be clicked there")
        expect(Set(new.layer!.animationKeys() ?? []).isSuperset(of: ["position", "bounds.size.width", "opacity"]) && plus.layer?.animation(forKey: "position") != nil, "while the picture of it still grows \(new.layer!.animationKeys() ?? [])")
        await see.rest(0.5)
        let seen = new.layer!.presentation()!, seenPlus = plus.layer!.presentation()!
        expect(seen.bounds.width < 217 && seen.opacity < 1 && seenPlus.frame.minX < plus.frame.minX, "halfway it is \(Int(seen.bounds.width)) wide")
        // The next change starts from there.
        window.newTab(nil)
        see.settle()
        let after = plus.layer!.presentation()!.frame.minX
        expect(abs(after - seenPlus.frame.minX) < 25 && plus.layer!.animationKeys() == ["position"], "a second one goes on from what is seen \(Int(seenPlus.frame.minX)) \(Int(after)) of \(Int(plus.frame.minX))")
        strip.layer!.speed = 1
        await see.calm()
        window.close(window.selected!)
        see.settle()
        let calm = await see.calm()
        expect(see.moving.isEmpty, "then everything rests, after \(Int(calm * 1000)) ms \(see.moving)")

        // Closing
        let third = window.tabs[2], before = see.item(third).frame
        window.close(third)
        see.settle()
        expect(see.item(window.tabs[2]).frame == before && see.item(window.tabs[2]).layer!.animation(forKey: "position") != nil, "the next tab is in the place of a closed one, and slides there")
        expect(see.items.count == window.tabs.count + 1 && see.items.filter(\.isLeaving).allSatisfy { $0.hitTest(NSPoint(x: before.midX, y: before.midY)) == nil }, "the closed one is only a picture")
        await see.calm()
        expect(see.items.count == window.tabs.count && see.moving.isEmpty, "and soon gone")


        // How it looks on the way
        for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            NSApp.appearance = NSAppearance(named: look)
            await still(see, "70-opening-\(name)") { window.newTab(nil) }
            await still(see, "71-closing-\(name)") { window.close(window.tabs[1]) }
        }
        await still(see, "72-pinning-dark", isTidy: false) { window.pin(window.tabs[2], true) }

        // Moving one by hand
        func press(_ tab: Tab) -> NSRect {
            let frame = see.item(tab).frame, at = see.item(tab).superview!.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
            strip.press(tab, NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            return frame
        }
        let moved = window.tabs[1], from = press(moved), other = window.tabs[2]
        strip.pull(to: NSPoint(x: from.midX + 150, y: 14))
        see.settle()
        expect(window.tabs[2] === moved && see.item(moved).frame.minX == from.minX + 150 && see.item(moved).layer!.animation(forKey: "position") == nil, "a tab that is dragged stays under the pointer")
        expect(see.item(other).frame.minX == from.minX && see.item(other).layer!.animation(forKey: "position") != nil, "the others slide out of its way")
        await still(see, "73-dragging-dark", isTidy: false) { strip.pull(to: NSPoint(x: from.midX + 160, y: 14)) }
        strip.release()
        see.settle()
        expect(see.item(moved).frame.minX == from.minX + 220 && see.item(moved).layer!.animation(forKey: "position") != nil, "and it settles when it is let go")
        await see.rest()

        // Many at once
        for _ in 0..<100 { window.newTab(nil) }
        see.settle()
        // The one that was selected may still lose its colour.
        expect(Set(see.moving).isSubset(of: ["backgroundColor"]) && see.items.count == window.tabs.count, "a hundred new tabs are just there \(see.moving.count)")
        var most = 0
        for _ in 0..<30 { window.close(window.tabs[3]); see.settle(); most = max(most, see.items.count - window.tabs.count) }
        let busy = see.moving.count
        await see.calm()
        expect(most <= 3 && see.items.count == window.tabs.count && see.moving.isEmpty, "of 30 closed quickly nothing is left (\(most) pictures at most, \(busy) animations)")
        window.window.orderOut(nil)
        window.close(window.tabs[3])
        see.settle()
        expect(see.items.count == window.tabs.count, "nor of one closed in a hidden window")
        window.window.orderBack(nil)

        // The pointer
        func filled() -> Int { see.items.filter(\.isHovered).count }
        while window.tabs.count > 2 { window.close(window.tabs.last!) }
        see.settle()
        var at = plus.superview!.convert(NSPoint(x: plus.frame.midX, y: 14), to: nil)
        strip.pointer = { at }
        var highest = 0
        var places: Set<CGFloat> = []
        for i in 0..<25 {
            window.newTab(nil); see.settle(); if i % 5 == 0 { strip.pointerMoved() }; highest = max(highest, filled())
            if see.items.last!.frame.width < 216 { places.insert(plus.frame.minX) }
        }
        expect(places.count == 1, "once the strip is full, the button for a new tab stays where it is \(places)")
        expect(highest == 1 && filled() == 1, "with the pointer resting on the strip, one tab at most is lit \(highest) \(filled())")
        expect(see.items.filter(\.hasLine).count == window.tabs.count - 4 && see.items.allSatisfy { !$0.clipsToBounds }, "there is a line between two plain ones, and none beside a filled one")
        await picture(window, "74-pointer-dark")
        strip.isDim = true
        await picture(window, "80-behind-dark")
        NSApp.appearance = NSAppearance(named: .aqua)
        await picture(window, "81-behind-light")
        strip.isDim = false
        let lit = see.items.first(where: \.isHovered)!, i = window.tabs.firstIndex(of: lit.tab!)!
        strip.close(lit)
        see.settle()
        expect(filled() == 1 && see.item(window.tabs[i]).isHovered && see.item(window.tabs[i]).frame.minX == lit.frame.minX, "closing it with the mouse puts the next one under the pointer")
        at = NSPoint(x: 600, y: 300)
        strip.pointerMoved()
        expect(filled() == 0, "and none is lit when the pointer leaves")

        // Costs
        for count in [5, 60] {
            while window.tabs.count > count { window.close(window.tabs.last!) }
            while window.tabs.count < count { window.newTab(nil) }
            see.settle()
            await see.rest()
            var times: [Motion.Amount: (open: [Double], lay: [Double])] = [:]
            for _ in 0..<8 {
                for amount in [Motion.Amount.none, .all] {
                    Motion.chosen = amount
                    let start = CACurrentMediaTime()
                    window.newTab(nil)
                    let opened = CACurrentMediaTime()
                    root.layoutSubtreeIfNeeded()
                    times[amount, default: ([], [])].open.append((opened - start) * 1000)
                    times[amount, default: ([], [])].lay.append((CACurrentMediaTime() - opened) * 1000)
                    await see.calm()
                    window.close(window.selected!)
                    see.settle()
                    await see.calm()
                }
            }
            Motion.chosen = .all
            let (off, on) = (times[.none]!, times[.all]!)
            print(String(format: "       with %d tabs, newTab takes %.2f ms without movement and %.2f ms with it, the layout after it %.2f and %.2f ms", count, middle(off.open), middle(on.open), middle(off.lay), middle(on.lay)))
            expect(middle(on.open) < middle(off.open) * 1.3 + 0.3, "newTab is as fast with movement, among \(count) tabs")
            expect(middle(on.lay) - middle(off.lay) < 4, "and the layout well within a frame")
        }

        // Less movement
        while window.tabs.count > 4 { window.close(window.tabs.last!) }
        see.settle()
        await see.rest()
        Motion.chosen = .fades
        window.newTab(nil)
        see.settle()
        expect(Set(see.moving).isSubset(of: ["opacity", "backgroundColor"]) && !see.moving.isEmpty, "with Reduce Motion a tab only fades in \(Set(see.moving))")
        window.close(window.tabs[1])
        see.settle()
        expect(see.items.count == window.tabs.count, "and a closed one is gone at once")
        Motion.chosen = .all
        await see.rest()

        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    private func loading() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        Motion.chosen = .all
        let window = session.newWindow(), see = Seen(window: window), strip = see.strip
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        expect(strip.isDim, "tabs are grey in a window behind others")
        strip.isDim = false
        NSApp.appearance = NSAppearance(named: .darkAqua)
        for _ in 0..<3 { window.newTab(nil) }
        see.settle()
        await see.rest()
        let line = window.area.line, bar = line.layer!.sublayers![0], tab = window.selected!
        window.go(to: site.appending(path: "slow"))
        see.settle()
        expect(see.ring(tab) != nil && see.ring(tab)!.presentation()?.opacity ?? 0 == 0 && see.icon(tab).presentation()?.opacity ?? 1 == 1, "at first a page that loads shows no sign of it")
        await see.rest(0.5)
        expect(see.ring(tab)?.presentation()?.opacity == 1 && see.icon(tab).presentation()?.opacity == 0 && see.ring(tab)?.animation(forKey: "turn") != nil, "then a ring turns in place of the icon")
        let grown = bar.presentation()!.bounds.width
        expect(bar.presentation()!.opacity == 1 && grown > 0 && grown < window.area.bounds.width, "and a line grows above the page (\(Int(grown)) of \(Int(window.area.bounds.width)))")
        await picture(window, "75-loading-dark")
        NSApp.appearance = NSAppearance(named: .aqua)
        await until("the page loads") { !tab.isLoading }
        see.settle()
        expect(see.ring(tab) == nil && see.icon(tab).opacity == 1, "the ring is gone with it")
        await see.rest(0.6)
        expect(bar.presentation()!.opacity == 0 && line.since == nil && bar.animationKeys() == nil && see.moving.isEmpty, "and the line too, and nothing moves any more")
        // Sampled all the way.
        var shown: Float = 0
        window.go(to: site.appending(path: "other"))
        while tab.isLoading { shown = max(shown, see.ring(tab)?.presentation()?.opacity ?? 0); try? await Task.sleep(for: .milliseconds(5)) }
        print("       the quick page's ring got to", shown)
        let quick = window.selected!
        window.newTab(nil)
        window.go(to: site.appending(path: "slow"))
        await see.rest(0.5)
        await picture(window, "76-loading-light")
        let slow = window.selected!
        await until("the other page loads") { !slow.isLoading }
        await until("the first has its picture") { quick.picture != nil && quick.webView?.superview == nil }
        window.select(quick)
        await until("so has the slow one") { slow.picture != nil && slow.webView?.superview == nil }
        await window.sleep([slow])
        see.settle()
        let home = see.item(quick).frame
        strip.pointer = { strip.convert(NSPoint(x: home.midX, y: home.midY), to: nil) }
        see.settle()
        window.close(window.tabs[0])
        see.settle()
        await see.rest(0.25)
        expect(see.item(slow).isHovered && slow.isAsleep, "a sleeping tab that comes to lie under the pointer sleeps on")
        strip.pointerMoved()
        await until("until the pointer moves there and rests") { !slow.isAsleep }
        expect(see.ring(slow) == nil, "which shows no ring")
        strip.pointer = { nil }
        see.settle()
        window.select(quick)
        await until("it gets ready") { slow.isReady && !slow.isLoading }
        await window.sleep([slow])
        var rings = 0
        window.select(slow)
        see.settle()
        while !slow.isReady { rings += see.ring(slow) == nil ? 0 : 1; await see.rest(0.01) }
        expect(rings == 0, "a tab that wakes behind its picture shows no ring")
        await until("it has loaded") { !slow.isLoading }

        // At the side
        UserDefaults.standard.register(defaults: ["tabsAtSide": true, "sideWidth": 200])
        window.open(URLRequest(url: site.appending(path: "slow")), from: nil, select: false)
        session.followSettings()
        see.settle()
        expect(Set(see.moving).isSubset(of: ["opacity", "turn"]), "going to the side is not animated \(Set(see.moving))")
        await see.rest()
        await still(see, "77-side-opening-light") { window.newTab(nil) }
        await still(see, "78-side-closing-light") { window.close(window.tabs[2]) }
        let row = see.item(window.tabs[2]), y = row.frame.minY
        window.close(window.tabs[1])
        see.settle()
        expect(row.frame.minY == y - 32 && row.layer!.animation(forKey: "position") != nil, "the rows below a closed one move up")
        await see.rest()
        for _ in 0..<40 { window.newTab(nil) }
        window.open(URLRequest(url: site.appending(path: "slow")), from: window.tabs[1], select: false)
        see.settle()
        await see.rest(0.3)
        let hidden = window.tabs.first { $0.isLoading }!
        expect(see.item(hidden).frame.maxY < 0 && see.ring(hidden) == nil, "a tab that is scrolled away has no ring")
        window.select(window.tabs[1])
        see.settle()
        expect(see.ring(hidden) != nil, "until it is scrolled back")
        UserDefaults.standard.register(defaults: ["tabsAtSide": false])
        session.followSettings()
        see.settle()

        // While the app is stuck
        await until("everything has loaded") { !hidden.isLoading }
        while window.tabs.count > 4 { window.close(window.tabs.last!) }
        see.settle()
        await see.rest()
        strip.layer!.speed = 0.05
        strip.layer!.timeOffset = 0
        window.newTab(nil)
        see.settle()
        await stuck(window)
        strip.layer!.speed = 1
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    /// Takes two pictures from another thread while the main one does nothing.
    private func stuck(_ window: BrowserWindow) async {
        guard let content = try? await SCShareableContent.currentProcess, let target = content.windows.first(where: { $0.windowID == CGWindowID(window.window.windowNumber) }) else { return }
        let c = SCStreamConfiguration(), filter = SCContentFilter(desktopIndependentWindow: target)
        (c.width, c.height, c.showsCursor, c.ignoreShadowsSingleWindow) = (Int(window.window.frame.width), Int(window.window.frame.height), false, true)
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var images: [CGImage] = []
        nonisolated(unsafe) let (f, s) = (filter, c)
        DispatchQueue.global().async {
            for _ in 0..<2 {
                SCScreenshotManager.captureImage(contentFilter: f, configuration: s) { image, _ in
                    if let image { images.append(image) }
                    done.signal()
                }
                usleep(900_000)
            }
        }
        let start = CACurrentMediaTime()
        func block() { for _ in 0..<2 { _ = done.wait(timeout: .now() + 4) } }
        block()
        guard images.count == 2 else { return print("       no pictures while the main thread waited") }
        let strips = images.map { NSBitmapImageRep(cgImage: $0.cropping(to: CGRect(x: 0, y: 0, width: $0.width, height: 34))!).representation(using: .png, properties: [:]) }
        expect(strips[0] != strips[1], String(format: "tabs go on moving while the main thread is blocked for %.1f s", CACurrentMediaTime() - start))
        if let to = ProcessInfo.processInfo.environment["CHECK_PICTURES"] {
            for (i, strip) in strips.enumerated() { try? strip?.write(to: URL(filePath: to).appending(path: "79-stuck-\(i).png")) }
        }
    }

    // MARK: Servers with a certificate of their own, and names and passwords

    private func servers() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = await TestSite.start(with: Self.identity("One", in: folder)), other = await TestSite.start(with: Self.identity("Two", in: folder))
        let window = session.newWindow(), tab = window.selected!, certificates = window.profile.certificates
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        NSApp.appearance = NSAppearance(named: .aqua)
        func texts(_ view: NSView) -> [String] { ((view as? NSTextField)?.stringValue).map { [$0] } ?? view.subviews.filter { !$0.isHidden }.flatMap(texts) }
        func button(_ title: String, in view: NSView) -> NSButton? { (view as? NSButton).flatMap { $0.title == title && !$0.isHiddenOrHasHiddenAncestor ? $0 : nil } ?? view.subviews.lazy.compactMap { button(title, in: $0) }.first }
        func refused() -> SecTrust? { if case .failed(_, _, let trust?) = tab.trouble { trust } else { nil } }
        let page = safe.appending(path: "article")

        window.go(to: page)
        await until("a server nobody vouches for is not opened") { refused() != nil && !tab.isLoading }
        expect(texts(window.area).contains("This connection is not private") && tab.url == page, "the reason is there, and the address stays")
        await picture(window, "90-certificate")
        window.newTab(nil)
        window.go(to: URL(string: "http://127.0.0.1:1/")!)
        await until("a server that is not there is another matter") { if case .failed(_, _, nil) = window.selected!.trouble { true } else { false } }
        expect(button("Visit Anyway", in: window.area) == nil, "there is nothing to trust then")
        window.close(window.selected!)
        await until("back at the first") { window.selected === tab && button("Visit Anyway", in: window.area) != nil }
        let goOn = button("Visit Anyway", in: window.area)!
        _ = window.perform(goOn.action!, with: goOn)
        await until("the user can go on") { tab.trouble == nil && tab.title == "Article" && !tab.isLoading }
        expect(await js(tab, "return (await fetch('/app')).status") as? Int == 200, "and what the page asks for arrives")
        let menu = window.siteMenu().items.map(\.title)
        expect(menu.contains("Certificate Is Not Trusted") && menu.contains("Stop Trusting It"), "the menu of the site does not call it safe \(menu)")
        expect(Certificates(file: folder.appending(path: "Certificates/\(session.current.data).json")).accepts(tab.webView!.serverTrust!, at: Certificates.place(page)), "this is remembered for the next start")

        // As if this server had the certificate of the first when the user went on to it.
        let next = other.appending(path: "other")
        certificates.accept(tab.webView!.serverTrust!, at: Certificates.place(next))
        window.go(to: next)
        await until("one whose certificate has changed is asked about again") { refused() != nil }
        expect(texts(window.area).contains { $0.contains("another certificate") }, "which the page says")
        await picture(window, "91-certificate-changed")
        tab.trustServer()
        await until("it opens then") { tab.trouble == nil && tab.title == "Other" && !tab.isLoading }
        tab.distrustServer()
        expect(refused() != nil && !certificates.accepts(refused()!, at: Certificates.place(next)), "the user can change their mind")
        tab.reload()
        try? await Task.sleep(for: .milliseconds(500))
        expect(refused() != nil && !tab.isLoading, "and is asked again at once")
        window.go(to: page)
        await until("the other one is still trusted") { tab.trouble == nil && tab.title == "Article" && !tab.isLoading }
        let hidden = session.newWindow(isPrivate: true)
        expect(hidden.profile.certificates !== certificates, "private windows know nothing of it")
        hidden.window.close()

        // Names and passwords
        func sheet() -> NSWindow? { window.window.attachedSheet }
        window.go(to: site.appending(path: "secret"))
        await until("a page can ask for a name and a password") { sheet() != nil }
        await picture(sheet()!, "92-password")
        func answer(_ name: String, _ password: String, _ press: NSApplication.ModalResponse) {
            func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + view.subviews.flatMap(fields) }
            let both = fields(sheet()!.contentView!)
            (both[0].stringValue, both[1].stringValue) = (name, password)
            window.window.endSheet(sheet()!, returnCode: press)
        }
        answer("kea", "wrong", .alertFirstButtonReturn)
        await until("a wrong one is asked for again") { sheet().map { texts($0.contentView!).contains("The name or password was not right.") } ?? false }
        answer("kea", "nestor", .alertFirstButtonReturn)
        await until("the right one opens the page") { tab.title == "Secret" && !tab.isLoading }
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }
    /// A certificate made just now, that stays out of the keychain.
    private static func identity(_ name: String, in folder: URL) -> SecIdentity {
        func openssl(_ words: String...) {
            let run = Process()
            (run.executableURL, run.arguments, run.standardError, run.currentDirectoryURL) = (URL(filePath: "/usr/bin/openssl"), words, FileHandle.nullDevice, folder)
            try! run.run()
            run.waitUntilExit()
        }
        openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "\(name).key", "-out", "\(name).crt", "-days", "30", "-subj", "/CN=\(name)")
        openssl("pkcs12", "-export", "-in", "\(name).crt", "-inkey", "\(name).key", "-passout", "pass:check", "-out", "\(name).p12")
        var items: CFArray?
        SecPKCS12Import(try! Data(contentsOf: folder.appending(path: "\(name).p12")) as CFData, [kSecImportExportPassphrase: "check", kSecImportToMemoryOnly: true] as CFDictionary, &items)
        return (items as! [[String: Any]])[0][kSecImportItemIdentity as String] as! SecIdentity
    }

    // MARK: What is said about a tab

    private func tabCard() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        Motion.chosen = .all
        let window = session.newWindow(), see = Seen(window: window), strip = see.strip, card = strip.card
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        NSApp.appearance = NSAppearance(named: .darkAqua)
        func isUp() -> Bool { !card.isHidden }
        func rest(on tab: Tab?) {
            // It stays there, whatever the tabs do.
            let at = tab.map { see.item($0) }.map { $0.superview!.convert(NSPoint(x: $0.frame.midX, y: $0.frame.midY), to: nil) }
            strip.pointer = { at }
            strip.pointerMoved()
        }
        let article = window.selected!
        window.go(to: site.appending(path: "article"))
        let other = window.open(URLRequest(url: site.appending(path: "other")), from: nil, select: false)
        window.newTab(nil)
        let new = window.selected!
        await until("two pages load") { !article.isLoading && !other.isLoading && article.title == "Article" }
        await until("the first has its picture") { article.webView?.superview == nil }
        see.settle()
        strip.isDim = false

        rest(on: article)
        await see.rest(0.2)
        expect(!isUp() && card.title.stringValue.isEmpty, "a pointer that passes a tab brings up nothing, and nothing is made for it")
        await see.rest(0.4)
        expect(isUp() && card.title.stringValue == "Article" && card.address.stringValue == "127.0.0.1/article", "one that rests there is told its name and address: \(card.title.stringValue), \(card.address.stringValue)")
        expect(card.facts.stringValue.contains("MB") && card.facts.stringValue.contains("CPU"), "and what it uses: \(card.facts.stringValue)")
        let home = see.item(article), spot = home.convert(home.bounds, to: card.superview)
        expect(card.frame.minY == spot.maxY + 4 && card.frame.minX == spot.minX, "below the tab")
        await picture(window, "85-card-dark")
        rest(on: other)
        expect(isUp() && card.tab === other && card.address.stringValue.hasSuffix("/other"), "the next tab does not have to be waited for")
        window.mute(article, true)
        rest(on: article)
        expect(card.facts.stringValue.hasPrefix("Muted"), "it says that a tab is muted: \(card.facts.stringValue)")
        window.mute(article, false)
        strip.pointer = { nil }
        for _ in 0..<8 { strip.pointerMoved(); await see.rest(0.02) }
        expect(!isUp(), "it goes when the pointer is on no tab, also while that moves")
        rest(on: new)
        await see.rest(0.6)
        expect(isUp() && card.address.isHidden && card.facts.isHidden && card.frame.height < 40, "of a new tab there is only the name")
        rest(on: article)
        strip.press(article, NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        strip.release()
        strip.pointerMoved()
        await see.rest(0.6)
        expect(!isUp(), "a click sends it away, until the pointer comes back")
        rest(on: nil)

        // What the page does
        _ = try? await article.webView!.evaluateJavaScript("setInterval(() => { const end = performance.now() + 90; while (performance.now() < end); }, 100); 0")
        rest(on: article)
        await see.rest(1.8)
        let busy = card.facts.stringValue
        let share = busy.components(separatedBy: " · ").first { $0.contains("CPU") }.flatMap { Int($0.filter(\.isNumber)) } ?? 0
        expect((60...130).contains(share), "a page that keeps a core busy says so: \(busy)")
        rest(on: nil)
        window.select(new)
        await until("it has its picture") { article.webView?.superview == nil }
        await window.sleep([other, article])
        see.settle()
        // Not with the pointer, which would wake it.
        card.point(at: article, see.item(article), isBeside: false)
        await see.rest(0.6)
        expect(card.facts.stringValue == String(localized: "Asleep"), "of a sleeping one: \(card.facts.stringValue)")
        card.hide()

        // Long words, and little room
        NSApp.appearance = NSAppearance(named: .aqua)
        let long = window.open(URLRequest(url: site.appending(path: "other/" + String(repeating: "a-long-way-to-go/", count: 12))), from: nil, select: false)
        await until("a page with a long address loads") { !long.isLoading }
        see.settle()
        rest(on: long)
        await see.rest(0.6)
        expect(card.frame.height < 110 && card.superview!.bounds.contains(card.frame), "a long address ends after two lines \(card.frame)")
        await picture(window, "86-card-light")
        window.window.setContentSize(NSSize(width: 460, height: 400))
        see.settle()
        expect(!isUp(), "it goes when the window changes its size")
        rest(on: nil)
        rest(on: long)
        await see.rest(0.6)
        expect(isUp() && card.superview!.bounds.insetBy(dx: Look.gap, dy: Look.gap).contains(card.frame), "and stays inside a small one \(card.frame)")
        await picture(window, "87-card-small")
        window.close(long)
        see.settle()
        expect(!isUp(), "it goes with its tab")

        // At the side
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        UserDefaults.standard.register(defaults: ["tabsAtSide": true, "sideWidth": 200])
        session.followSettings()
        see.settle()
        rest(on: nil)
        rest(on: article)
        await see.rest(0.6)
        let row = see.item(article).convert(see.item(article).bounds, to: card.superview)
        expect(isUp() && card.frame.minX == row.maxX + 6 && card.frame.minY == row.minY, "at the side it is beside the tab")
        await picture(window, "88-card-side")
        UserDefaults.standard.register(defaults: ["tabsAtSide": false])
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    private func picture(_ window: BrowserWindow, _ name: String) async { await picture(window.window, name) }

    // MARK: Sync

    /// Two browsers with one account, and the real server beside them (`cargo build -p sync-server`).
    private func sync() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = AppDelegate.shared!, mail = folder.appending(path: "mail.txt")
        let repo = (0..<5).reduce(Bundle.main.bundleURL) { url, _ in url.deletingLastPathComponent() }
        let program = repo.appending(path: "target/debug/sync-server")
        guard FileManager.default.isExecutableFile(atPath: program.path) else { return expect(false, "the server is built: \(program.path)") }
        let made = Process(), secret = Pipe()
        (made.executableURL, made.arguments, made.standardOutput) = (program, ["secret"], secret)
        try! made.run()
        let key = String(decoding: secret.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let server = Process(), words = Pipe()
        (server.executableURL, server.standardError) = (program, words)
        server.environment = ["SYNC_SECRET": key, "SYNC_DB": folder.appending(path: "sync.db").path, "SYNC_LISTEN": "127.0.0.1:0", "SYNC_SIGNUP": "open", "SYNC_MAIL": "/usr/bin/tee -a \(mail.path)"]
        try! server.run()
        defer { server.terminate() }
        var said = ""
        while !said.hasSuffix("\n"), let more = try? words.fileHandleForReading.read(upToCount: 1), !more.isEmpty { said += String(decoding: more, as: UTF8.self) }
        guard let port = said.firstMatch(of: /:(\d+)\s*$/)?.1, let address = URL(string: "http://127.0.0.1:\(port)") else { return expect(false, "the server listens: \(said)") }

        session = try! Session(folder: folder.appending(path: "Mac"), server: address)
        let other = try! Session(folder: folder.appending(path: "Laptop"), server: address)
        app.useForChecks(session)
        let window = session.newWindow(), mac = session.syncer, laptop = other.syncer
        session.profiles.change(session.current.id, name: "Kererū", color: .green)
        window.profile.core.saveBookmark(url: "https://kea.example/", title: "Kea")
        window.profile.core.recordVisit(url: "https://kea.example/", title: "Kea")

        // A new account, step by step.
        let page = SettingsWindow(session: session, updater: nil), settings = page.window()
        page.show(.sync)
        settings.orderBack(nil)
        await picture(settings, "100-sync-signed-out")
        var form = AccountForm(.create, mac)
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: AccountView(form: form) {}))
        sheet.orderBack(nil)
        (form.email, form.password) = ("tui@example", "slow the sun")
        expect(!form.canGoOn, "an address has to be one")
        (form.email, form.password) = ("tui@example.org", "too short")
        expect(!form.canGoOn, "and the password long enough")
        form.password = "slow the sun down"
        await picture(sheet, "101-sync-create")
        await form.next()
        expect(form.step == .keep && form.recovery.count == 44 && !form.canGoOn, "the recovery code has to be kept first")
        // All of it has to be on the screen: two lines, and a sentence that takes two more.
        try? await Task.sleep(for: .milliseconds(200))
        expect(sheet.contentView!.fittingSize.height > 270, "and there is room for all of it: \(sheet.contentView!.fittingSize)")
        await picture(sheet, "102-sync-recovery-code")
        form.hasKept = true
        await form.next()
        await picture(sheet, "103-sync-mail")
        form.code = "00000000"
        await form.next()
        expect(form.step == .mail && form.problem == .Wrong && mac.email == nil, "a wrong code goes nowhere")
        await picture(sheet, "104-sync-wrong")
        await until("an email comes") { (try? String(contentsOf: mail, encoding: .utf8))?.isEmpty == false }
        form.code = (try? String(contentsOf: mail, encoding: .utf8))?.split(separator: "\r\n\r\n").last?.split(separator: "\n").first.map { $0.filter(\.isNumber) } ?? ""
        await form.next()
        expect(form.step == .done && mac.email == "tui@example.org", "the right one does")
        await picture(sheet, "105-sync-ready")
        let recovery = form.recovery, file = folder.appending(path: "Mac/Account.key")
        let mode = try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        expect(mode == 0o600 && (try? file.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true, "the keys are for this user only, and in no backup")
        await until("the first sync is done") { mac.last != nil && !mac.isRunning }

        // The other one.
        form = AccountForm(.signIn, laptop)
        (form.email, form.password) = (" Tui@example.org ", "not the password")
        await form.next()
        expect(form.step == .first && form.problem == .Wrong, "a wrong password does not sign in")
        form.password = "slow the sun down"
        await form.next()
        expect(form.step == .done && laptop.email != nil, "the right one does")
        let there = other.newWindow().profile.core
        await until("bookmarks and history are there") { there.isBookmarked(url: "https://kea.example/") && there.recentPages(text: "kea", limit: 9).count == 1 }
        expect(other.profiles.all.map(\.name) == ["Kererū"] && other.profiles.all[0].shade == .green, "the profile has its name and colour")
        window.go(to: site.appending(path: "article"))
        await until("a page loads") { window.selected?.title == "Article" }
        let url = window.selected!.url!.absoluteString
        expect(!window.isBookmarked, "it has no bookmark")
        there.saveBookmark(url: url, title: "Article")
        other.bookmarksChanged()
        await until("a bookmark goes up by itself") { laptop.last.map { -$0.timeIntervalSinceNow < 1 } == true && !laptop.isRunning && !there.bookmarks().isEmpty }
        try? await Task.sleep(for: .seconds(2.5))
        await mac.sync()
        expect(window.isBookmarked && mac.problem == nil, "and the star of the other one knows")
        await picture(window, "106-sync-star")

        // Codes from an app.
        form = AccountForm(.startCodes, mac)
        sheet.contentViewController = NSHostingController(rootView: AccountView(form: form) {})
        form.password = "slow the sun down"
        await form.next()
        expect(form.step == .setUp && form.link.hasPrefix("otpauth://totp/") && form.link.contains("tui@example.org"), "there is something to scan: \(form.link.prefix(60))…")
        await picture(sheet, "107-sync-codes")
        form.code = Self.code(form.secret!.secret)
        await form.next()
        expect(form.step == .done, "codes are on")
        await mac.sync()
        page.show(.sync)
        await until("the page knows both") { (try? await mac.ask { try $0.info() })?.devices.count == 2 }
        await mac.sync()
        try? await Task.sleep(for: .milliseconds(600))
        await picture(settings, "108-sync-signed-in")

        // Without the password, which signs out all others.
        form = AccountForm(.forgot, laptop)
        (form.email, form.oldRecovery, form.newPassword) = ("tui@example.org", recovery.lowercased(), "another long password")
        await form.next()
        form.hasKept = true
        await form.next()
        expect(form.step == .done && laptop.email != nil && form.recovery != recovery, "the recovery code sets a new password")
        await mac.sync()
        expect(mac.email == nil && mac.problem == .SignedOut && mac.lost == "tui@example.org" && !FileManager.default.fileExists(atPath: file.path), "the other one is signed out")
        expect(window.isBookmarked, "and keeps everything")
        try? await Task.sleep(for: .milliseconds(300))
        await picture(settings, "109-sync-lost")

        await laptop.signOut()
        expect(laptop.email == nil && there.bookmarks().count == 2, "signing out leaves everything, too")
        expect(await (try? laptop.signIn("tui@example.org", "another long password")) == true, "and in again")
        server.terminate()
        server.waitUntilExit()
        await laptop.sync()
        expect(laptop.problem == .Offline && laptop.email != nil, "without a server it goes on later")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }
    /// As an app shows it now (RFC 6238).
    private static func code(_ secret: String) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"), bits = secret.compactMap(letters.firstIndex).map { String($0 + 32, radix: 2).dropFirst() }.joined()
        let key = stride(from: 0, to: bits.count / 8 * 8, by: 8).map { UInt8(bits.dropFirst($0).prefix(8), radix: 2)! }
        let step = withUnsafeBytes(of: UInt64(Date.now.timeIntervalSince1970 / 30).bigEndian) { Data($0) }
        let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: step, using: SymmetricKey(data: key))), at = Int(mac[19] & 15)
        let number = mac[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } & 0x7fff_ffff
        return String(format: "%06d", number % 1_000_000)
    }

    // MARK: The new tab page

    private func homePage() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = AppDelegate.shared!
        app.useForChecks(session)
        TestSite.files["/"] = Data("<title>Front</title>Front".utf8)
        func every<V: NSView>(_ kind: V.Type, in view: NSView?) -> [V] { view.map { [$0].compactMap { $0 as? V } + $0.subviews.flatMap { every(kind, in: $0) } } ?? [] }
        func buttons(_ window: BrowserWindow) -> [HomeButton] { every(HomeButton.self, in: window.area).filter { !$0.isHidden } }
        func names(_ window: BrowserWindow, rows: Bool = false) -> [String] { buttons(window).filter { $0.isRow == rows }.map { $0.accessibilityLabel() ?? "" } }
        func button(_ name: String, in window: BrowserWindow) -> HomeButton? { buttons(window).first { $0.accessibilityLabel() == name } }
        func isTyping(_ window: BrowserWindow) -> Bool { window.omnibox.field.currentEditor() != nil && window.window.firstResponder === window.omnibox.field.currentEditor() }
        func set(_ defaults: [String: Any]) { UserDefaults.standard.register(defaults: defaults); session.followSettings() }

        // A fresh profile
        let window = session.newWindow(), core = window.profile.core
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        await until("a fresh profile gets a button to import") { every(NSButton.self, in: window.area).contains { $0.title == Command.importData.title && !$0.isHiddenOrHasHiddenAncestor } }
        expect(buttons(window).isEmpty && isTyping(window), "and nothing else, with the address field ready")
        NSApp.appearance = NSAppearance(named: .aqua)
        await picture(window, "70-fresh")

        // Some sites. A few have an icon.
        let known: [(String, Int, String, NSColor)] = [
            ("https://www.wikipedia.org/wiki/Hawk", 30, "book.fill", .darkGray), ("https://github.com/a/b", 24, "chevron.left.forwardslash.chevron.right", .purple),
            ("https://news.ycombinator.com/item", 18, "", .orange), ("https://mail.proton.me/u/0", 15, "envelope.fill", .systemIndigo), ("https://developer.apple.com/documentation", 12, "hammer.fill", .systemBlue),
            ("https://rossi.nz/", 9, "", .black), ("https://www.rnz.co.nz/news", 7, "newspaper.fill", .systemRed), ("http://localhost:5173/", 5, "", .black), ("https://ninth.example/", 2, "", .black),
        ]
        let icons = folder.appending(path: "Icons/\(session.profiles.all[0].data)")
        try! FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        for (url, visits, symbol, color) in known {
            for i in 0..<visits { core.recordVisit(url: url + (i % 3 == 0 ? "" : "?\(i)"), title: "A page") }
            guard !symbol.isEmpty, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 24, weight: .bold).applying(.init(paletteColors: [color]))),
                  let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
            let scale = 32 / max(image.size.width, image.size.height), size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: NSRect(x: 16 - size.width / 2, y: 16 - size.height / 2, width: size.width, height: size.height))
            NSGraphicsContext.restoreGraphicsState()
            try! small.representation(using: .png, properties: [:])!.write(to: icons.appending(path: URL(string: url)!.host()! + ".png"))
        }
        session.historyChanged()
        let sites = ["wikipedia.org", "github.com", "news.ycombinator.com", "mail.proton.me", "developer.apple.com", "rossi.nz", "rnz.co.nz", "localhost:5173"]
        await until("the sites come in order, one tile for each") { names(window) == sites }
        window.window.contentView!.layoutSubtreeIfNeeded()
        expect(Set(buttons(window).map(\.frame.minY)).count == 1, "in one row")
        await picture(window, "71-sites")
        for (url, name) in [("https://webkit.org/blog/", "WebKit Blog"), ("https://www.wikipedia.org/wiki/Falcon", "Falcon – Wikipedia, the free encyclopedia"), ("https://doc.rust-lang.org/std/", "std – Rust")] { core.saveBookmark(url: url, title: name) }
        session.bookmarksChanged()
        await until("bookmarks are a second row") { names(window).suffix(3) == ["WebKit Blog", "Falcon – Wikipedia, the free encyclopedia", "std – Rust"] }

        // Tabs closed lately
        window.go(to: site.appending(path: "article"))
        let article = window.selected!
        await until("a page loads") { article.title == "Article" && !article.isLoading }
        window.newTab(nil)
        window.go(to: site.appending(path: "other"))
        let other = window.selected!
        await until("and another") { other.title == "Other" && !other.isLoading }
        window.newTab(nil)
        window.close(article)
        window.close(other)
        await until("closed tabs are listed, the last first") { names(window, rows: true) == ["Other", "Article"] }
        expect(isTyping(window) && window.tabs.count == 1, "the address field is still ready")
        await picture(window, "72-light")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await picture(window, "73-dark")
        NSApp.appearance = NSAppearance(named: .aqua)
        button("Article", in: window)?.performClick(nil)
        expect(window.selected === article && window.tabs.count == 1, "one of them comes back in place of the empty tab")
        window.newTab(nil)
        await until("and is off the list") { names(window, rows: true) == ["Other"] }

        // Using the tiles
        let here = site.host()! + ":\(site.port!)"
        for i in 0..<60 { core.recordVisit(url: site.appending(path: "article").absoluteString + "?\(i)", title: "") }
        window.newTab(nil)
        await until("the next new tab knows what was visited") { names(window).first == here }
        let middle = button(here, in: window)!, at = middle.convert(NSPoint(x: middle.bounds.midX, y: 20), to: nil)
        func press(_ type: CGEventType, _ kind: CGMouseButton) -> NSEvent {
            // Only an event from Core Graphics can be of the middle button.
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: kind)!
            return NSEvent(cgEvent: event)!
        }
        expect(press(.otherMouseUp, .center).buttonNumber == 2, "the middle button")
        let screen = NSScreen.screens[0].frame.height
        middle.menu(for: press(.otherMouseUp, .center)).map { choose("Open in New Tab", in: $0) }
        await until("a site opens in a new tab behind this one") { window.tabs.contains { $0.title == "Front" } && window.selected?.url == nil }
        expect(isTyping(window), "which leaves the address field alone")
        // Straight to the tile, because a click on the window could bring it to the front.
        middle.otherMouseUp(with: NSEvent(cgEvent: CGEvent(mouseEventSource: nil, mouseType: .otherMouseUp, mouseCursorPosition: CGPoint(x: at.x, y: screen - at.y), mouseButton: .center)!)!)
        expect(window.tabs.count == 5 && window.selected?.url == nil, "so does a click with the middle button")
        // A press while the last event is a click with Command.
        NSApp.postEvent(NSEvent.mouseEvent(with: .leftMouseUp, location: at, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: true)
        _ = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .eventTracking, dequeue: true)
        middle.performClick(nil)
        await until("and one with Command") { window.tabs.count == 6 && window.selected?.url == nil && isTyping(window) }
        choose("Remove", in: button("rossi.nz", in: window)?.menu(for: press(.otherMouseUp, .center)))
        await until("a site can be removed, and the next one moves up") { !names(window).contains("rossi.nz") && buttons(window).filter { !$0.isRow }.count == 11 }
        core.recordVisit(url: "https://rossi.nz/", title: "")
        session.historyChanged()
        try? await Task.sleep(for: .milliseconds(200))
        expect(!names(window).contains("rossi.nz"), "it stays away after another visit")
        choose("Remove Bookmark", in: button("std – Rust", in: window)?.menu(for: press(.otherMouseUp, .center)))
        await until("a bookmark, too") { !names(window).contains("std – Rust") && core.bookmarks().count == 2 }

        // The keyboard
        var reached: [String] = []
        (window.omnibox.field.currentEditor() as? NSTextView)?.insertTab(nil)
        for _ in 0..<40 {
            defer { window.window.selectNextKeyView(nil) }
            if let button = window.window.firstResponder as? HomeButton { reached.append(button.accessibilityLabel() ?? "") } else if !reached.isEmpty { break }
        }
        expect(reached == names(window) + names(window, rows: true), "the Tab key goes through all of them \(reached)")
        let spoken = buttons(window).map { NSAccessibility.unignoredDescendant(of: $0) as? any NSAccessibilityProtocol }
        expect(spoken.map { $0?.accessibilityRole() } == spoken.map { _ in .button } && spoken.map { $0?.accessibilityLabel() } == buttons(window).map { $0.accessibilityLabel() }, "they are buttons for VoiceOver")
        if let first = button(here, in: window) {
            window.window.makeFirstResponder(first)
            await picture(window, "74-keyboard")
            first.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        }
        let front = window.selected!
        await until("Return opens the site in this tab") { front.title == "Front" && !front.isLoading }

        // Sizes and directions
        window.newTab(nil)
        await until("the page is there again") { !buttons(window).isEmpty }
        func isTidy() -> Bool {
            window.window.contentView!.layoutSubtreeIfNeeded()
            let frames = buttons(window).map(\.frame)
            return frames.allSatisfy { $0.minX >= 0 && $0.maxX <= window.area.bounds.width && $0.width > 0 } && !frames.indices.contains { i in frames[..<i].contains { $0.intersects(frames[i]) } }
        }
        window.window.setContentSize(NSSize(width: 560, height: 640))
        expect(isTidy() && Set(buttons(window).prefix(8).map(\.frame.minY)).count == 2, "in a narrow window they wrap")
        await picture(window, "75-narrow")
        set(["tabsAtSide": true])
        window.window.setContentSize(NSSize(width: 480, height: 320))
        expect(isTidy(), "in the smallest one, with tabs at the side, too")
        await picture(window, "76-smallest")
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        expect(isTidy(), "and in a large one")
        await picture(window, "77-side")
        set(["tabsAtSide": false])
        for view in every(NSView.self, in: window.window.contentView) { view.userInterfaceLayoutDirection = .rightToLeft; view.needsLayout = true }
        expect(isTidy() && buttons(window)[0].frame.minX > buttons(window)[1].frame.minX, "from right to left, the first is at the right")
        await picture(window, "78-right-to-left")
        for view in every(NSView.self, in: window.window.contentView) { view.userInterfaceLayoutDirection = .leftToRight; view.needsLayout = true }

        // How long the keys wait for a new tab, and for its first picture
        let clock = ContinuousClock(), page = front
        func measure() async -> (focus: Duration, drawn: Duration) {
            var focus: [Duration] = [], drawn: [Duration] = []
            for _ in 0..<40 {
                window.select(page)
                try? await Task.sleep(for: .milliseconds(20))
                let start = clock.now
                window.newTab(nil)
                focus.append(clock.now - start)
                if !isTyping(window) { expect(false, "ready for typing") }
                window.window.displayIfNeeded()
                CATransaction.flush()
                drawn.append(clock.now - start)
                try? await Task.sleep(for: .milliseconds(20))
                window.close(window.selected!)
            }
            return (focus.sorted()[20], drawn.sorted()[20])
        }
        let with = await measure()
        set(["showsSites": false])
        window.newTab(nil)
        await until("the page can be turned off") { buttons(window).isEmpty }
        window.close(window.selected!)
        let without = await measure()
        set(["showsSites": true])
        let more = await measure()
        print("       new tab ready for typing: \(with.focus) with the page, \(without.focus) without, \(more.focus) with it again")
        print("       and drawn: \(with.drawn) with the page, \(without.drawn) without, \(more.drawn) with it again")
        expect(with.focus < .milliseconds(16), "a new tab is ready within a frame")

        // Hundreds of them
        window.newTab(nil)
        await until("the page is back") { !buttons(window).isEmpty }
        let before = Set(every(NSView.self, in: window.home).map(ObjectIdentifier.init)), webViews = window.tabs.compactMap(\.webView)
        // WebKit's own count of its processes.
        func count() -> Int { (webViews.first?.value(forKeyPath: "configuration.processPool._webProcessCount") as? NSNumber)?.intValue ?? -1 }
        let processes = count(), memory = Self.footprint
        var times: [Duration] = []
        for _ in 0..<300 {
            let start = clock.now
            window.newTab(nil)
            times.append(clock.now - start)
            await Task.yield()
        }
        expect(isTyping(window), "after 300 new tabs the address field is ready")
        try? await Task.sleep(for: .seconds(1))
        let after = Set(every(NSView.self, in: window.home).map(ObjectIdentifier.init))
        expect(every(HomePage.self, in: window.window.contentView).count == 1 && after == before, "they share one page with the same \(after.count) views")
        expect(window.tabs.compactMap(\.webView) == webViews, "no web view was made")
        expect(count() == processes && processes > 0, "and no web process started, \(processes) before and \(count()) after")
        print("       per tab: \(times[..<20].sorted()[10]) for the first 20, \(times[280...].sorted()[10]) for the last 20, all in \(times.reduce(.zero, +))")
        print("       memory: \(memory) MB before, \(Self.footprint) MB after")

        // A long history
        let long = Core()
        for i in 0..<30_000 { long.recordVisit(url: "https://www.site\(i % 2500).example/page/\(i)", title: "Page \(i)") }
        let looks = (0..<20).map { _ in clock.measure { _ = long.topSites(limit: 8) } }.sorted()
        expect(looks[10] < .milliseconds(5), "the top sites of 30,000 pages take \(looks[10])")

        // Deleting, and private windows
        await window.profile.delete(since: .distantPast, history: true, sites: false, files: false)
        session.historyChanged()
        await until("deleting the history empties it") { !names(window).contains("wikipedia.org") && names(window).contains("WebKit Blog") }
        core.recordVisit(url: "https://rossi.nz/", title: "")
        expect(core.topSites(limit: 5).map(\.host) == ["rossi.nz"], "and forgets what was removed")
        let hidden = session.newWindow(isPrivate: true)
        hidden.window.setContentSize(NSSize(width: 1240, height: 820))
        expect(hidden.home == nil && every(HomePage.self, in: hidden.window.contentView).isEmpty && isTyping(hidden), "a private window has none of this")
        await picture(hidden, "79-private")
        weak let gone = session.newWindow()
        await until("another window has the page, too") { gone.map { !buttons($0).isEmpty } == true }
        gone?.window.close()
        await until("which goes with it when it is closed") { gone == nil }
        session.storage.flush()
        expect(session.storage.takeError() == nil, "everything is written")
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }
    /// In megabytes.
    private static var footprint: Int {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        return Int(info.ri_phys_footprint / 1_048_576)
    }

    private func picture(_ window: NSWindow, _ name: String) async {
        guard let to = ProcessInfo.processInfo.environment["CHECK_PICTURES"] else { return }
        try? await Task.sleep(for: .milliseconds(400))
        guard let content = try? await SCShareableContent.currentProcess,
              let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { return print("       no picture of", name) }
        let c = SCStreamConfiguration()
        (c.width, c.height) = (Int(window.frame.width * 2), Int(window.frame.height * 2))
        (c.showsCursor, c.ignoreShadowsSingleWindow) = (false, true)
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: c)
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: to).appending(path: name + ".png"))
        } catch {
            // Not possible while a sheet or popup hangs on a window. Then without what WebKit draws.
            guard let view = window.contentView?.superview, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: URL(filePath: to).appending(path: name + ".png"))
        }
    }

    // MARK: Reports

    private func report() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (window, _) = windowForClicks(), app = AppDelegate.shared!
        Trail.forget()
        window.go(to: site.appending(path: "article"))
        await until("a page loads") { window.selected?.title == "Article" && window.selected?.isLoading == false }
        // As with a click, a key and a menu item without a method of its own.
        NSApp.sendAction(#selector(BrowserWindow.zoomIn), to: window, from: nil)
        NSApp.sendAction(#selector(BrowserWindow.zoomIn), to: window, from: nil)
        let secret = NSMenuItem.action("Kererū at rossi.nz") {}
        NSApp.sendAction(secret.action!, to: secret.target, from: secret)
        window.selected!.failed(NSError(domain: NSURLErrorDomain, code: -1003, userInfo: [NSLocalizedDescriptionKey: "kererū.example was not found"]), at: site)
        let trail = Trail.lines()
        print(trail.map { "       " + $0 }.joined(separator: "\n"))
        expect(trail.count == 3 && trail[0].hasSuffix("zoomIn ×2") && trail[1].contains("menu item Checks ") && trail[2].hasSuffix("page failed: NSURLErrorDomain -1003"), "it is known what was clicked and what failed")
        expect(!trail.joined().contains("ererū") && !trail.joined().contains("127.0"), "but not the names of anything")
        for i in 0..<200 { Trail.add(i % 2 == 0 ? "even" : "odd") }
        expect(Trail.lines().count == 50 && Trail.lines(500).count <= 80, "only the last ones are kept")

        app.reportProblem(nil)
        let panel = app.panels.window("Report")!, report = app.report!
        expect(report.isEmpty && !report.hasLog && !report.hasExtensions, "a new report is empty, without the log")
        try? await Task.sleep(for: .milliseconds(400))
        await picture(panel, "95-report")
        report.what = "The tab bar flickers when I open the tenth tab.\nIt should stay still."
        report.email = "tui@example.org"
        let text = report.text
        expect(text.hasPrefix("The tab bar flickers") && text.contains("Answer to: tui@example.org") && text.contains(AppDelegate.version) && text.contains("Done lately:"), "it has the words, the versions and the trail")
        for word in [NSUserName(), NSFullUserName(), ProcessInfo.processInfo.hostName, "127.0.0.1", "Article"] { expect(!text.contains(word), "it does not have “\(word)”") }
        report.hasDetails = false
        report.hasTrail = false
        report.hasCrash = false
        report.email = " "
        expect(report.text == report.what, "all of it can be left out")
        (report.hasDetails, report.hasTrail) = (true, true)

        // The log
        os_log(.error, "Could not open https://kereru.example/nest?chick=2 or tui.example.com for %{public}@", NSUserName())
        let start = ContinuousClock.now
        report.hasLog = true
        expect(report.isReading, "sending waits for the log")
        await until("the log is read") { !report.isReading }
        print("       in", ContinuousClock.now - start, "with", report.log!.count, "lines")
        let ours = report.log!.filter { $0.contains("Could not open") }
        expect(ours.count == 1 && ours[0] == "Could not open (address) or (address) for (me)", "errors come without addresses and names: \(ours)")
        print(report.log!.suffix(12).map { "       " + $0 }.joined(separator: "\n"))

        // Pictures
        let shot = await ReportView.browserWindow()
        expect(shot != nil && shot!.width == Int(window.window.frame.width * window.window.backingScaleFactor), "the browser window can be in it")
        if let shot { await report.add(shot) }
        let noise = CGContext(data: nil, width: 5000, height: 3000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        arc4random_buf(noise.data!, noise.bytesPerRow * 3000)
        for _ in 0..<5 { await report.add(noise.makeImage()!) }
        let sizes = report.shots.map(\.data.count)
        expect(report.shots.count == 4 && sizes.reduce(0, +) <= Int(reportRoom()), "at most four, small enough together: \(sizes)")
        try? await Task.sleep(for: .milliseconds(400))
        await picture(panel, "96-report-full")
        let all = NSHostingController(rootView: ReportView(report: report, close: { _ in }, showsAll: true))
        all.sizingOptions = .preferredContentSize
        let other = NSWindow(contentViewController: all)
        other.isReleasedWhenClosed = false
        other.orderBack(nil)
        try? await Task.sleep(for: .milliseconds(400))
        await picture(other, "97-report-all")
        other.close()

        // Sending
        let inbox = await Inbox.start()
        do throws(Report.Failure) { try await report.send(to: inbox, key: Self.reportKey) } catch { expect(false, "it is sent: \(error)") }
        // Only when asked to: the whole way, to the server that the app was built for.
        if ProcessInfo.processInfo.environment["CHECK_SENDS_FOR_REAL"] != nil {
            do throws(Report.Failure) { try await report.send(); print("       sent for real") } catch { expect(false, "the real server takes it: \(error)") }
        }
        let body = Inbox.last.body, sealed = ((try? JSONSerialization.jsonObject(with: body)) as? [String: String])?["sealed"].flatMap { Data(base64Encoded: $0) }
        expect(Inbox.last.head.hasPrefix("POST /v1/feedback ") && sealed?.count == 4 << 20 && sealed?.range(of: Data("tab bar".utf8)) == nil, "a report of a common size arrives, and can't be read on the way")
        print(Inbox.last.head.split(separator: "\r\n").map { "       " + $0 }.joined(separator: "\n"))
        expect(!Inbox.last.head.contains(Report.name) && !Inbox.last.head.contains("Darwin") && !Inbox.last.head.lowercased().contains("cookie"), "nothing around it says who it is from")
        for (status, wanted) in [(429, "tooMany"), (413, "full"), (500, "unreachable")] {
            Inbox.status = status
            do throws(Report.Failure) { try await report.send(to: inbox, key: Self.reportKey); expect(false, "\(status) is a failure") } catch { expect("\(error)" == wanted, "\(status) means \(error)") }
        }
        if let real = ProcessInfo.processInfo.environment["CHECK_SERVER"] {
            do throws(Report.Failure) { try await report.send(to: URL(string: real), key: Self.reportKey); expect(true, "a real server takes it") } catch { expect(false, "a real server takes it: \(error)") }
        }

        // Closing and opening again
        app.panels.close("Report")
        app.reportProblem(nil)
        expect(app.report === report && !report.isEmpty && app.panels.window("Report") != nil, "what was written is still there after closing the window")
        app.panels.close("Report")

        // A crash
        let old = folder.appending(path: "Crashes")
        try! FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let long = #"{"exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},"termination":{"indicator":"Trace/BPT trap: 5"},"crashReporterKey":"ABCD-1","bootSessionUUID":"ABCD-2","asi":{"libswiftCore.dylib":["Fatal error at https://kereru.example/"]},"faultingThread":0,"threads":[{"frames":[{"imageOffset":9,"symbol":"main","symbolLocation":4,"imageIndex":0},{"imageOffset":7,"imageIndex":5}]}],"usedImages":[{"name":"Browser"}]}"#
        for name in ["Browser-1.ips", "Browser Dev-1.ips"] { try! Data((#"{"app_version":"1.2","build_version":"34","os_version":"macOS 27.0"}"# + "\n" + long).utf8).write(to: old.appending(path: name)) }
        let crash = Crash.last(in: old, named: "Browser")?.lines ?? []
        expect(crash == ["version 1.2 (34), macOS 27.0", "EXC_BREAKPOINT, SIGTRAP, Trace/BPT trap: 5", "Fatal error at (address)", "thread 0", "  Browser  main + 4", "  ?  + 7"], "a crash is told in a few lines: \(crash)")
        expect(Crash.last(in: old, named: "Other") == nil, "that of another app is not ours")
        if let real = Crash.last() { print("       a real one:\n" + real.lines.prefix(16).map { "       " + $0 }.joined(separator: "\n")) }
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }
    private static let reportKey = (try? String(contentsOf: Bundle.main.url(forResource: "ReportKey", withExtension: "txt")!, encoding: .utf8)) ?? ""

    // MARK: Right clicks

    // None of these menus is opened, because an open one waits for the user.

    private func item(_ title: String, _ menu: NSMenu) -> NSMenuItem? { menu.items.first { $0.title == title } }
    /// What cannot be chosen.
    private func off(_ menu: NSMenu) -> [String] {
        menu.update()
        let items = menu.items.filter { !$0.isSeparatorItem }, off = items.filter { !$0.isEnabled }.map(\.title)
        // Not even one is right for no menu, so say what could be behind it.
        if off.count == items.count, off.count > 1 {
            print("       all are off: finds its own", menu.autoenablesItems, "question", NSApp.modalWindow?.title ?? "none", "active", NSApp.isActive, "hidden", NSApp.isHidden, "policy", NSApp.activationPolicy().rawValue, "launched", NSRunningApplication.current.isFinishedLaunching,
                  // While another account has the screen, macOS turns all of them off, and nothing is wrong.
                  "on the screen", (CGSessionCopyCurrentDictionary() as? [String: Any])?[kCGSessionOnConsoleKey as String] ?? "?")
        }
        return off
    }
    private func timed<T>(_ what: String, _ run: () -> T) -> T {
        let start = CACurrentMediaTime(), result = run()
        print(String(format: "       %@: %.2f ms", what, (CACurrentMediaTime() - start) * 1000))
        return result
    }
    private func load(_ path: String, _ title: String, in window: BrowserWindow) async {
        window.go(to: site.appending(path: path))
        await until("\(title) loads") { window.selected!.title == title && !window.selected!.isLoading }
    }
    /// A window for right clicks, and a clipboard that is not the user's.
    private func windowForClicks() -> (BrowserWindow, NSPasteboard) {
        AppDelegate.shared!.useForChecks(session)
        BrowserWindow.clipboard = NSPasteboard.withUniqueName()
        let window = session.newWindow()
        window.window.setContentSize(NSSize(width: 1240, height: 820))
        return (window, BrowserWindow.clipboard)
    }

    /// Back, forward, reload, the address field and the page.
    private func buttonMenus() async {
        defer { try? FileManager.default.removeItem(at: folder); BrowserWindow.clipboard.releaseGlobally() }
        let (window, board) = windowForClicks()
        TestSite.files["/kept.js"] = Data("1".utf8)
        TestSite.files["/cached"] = Data("<title>Cached</title><script src=/kept.js></script>Cached".utf8)
        // Back and forward
        await load("article", "Article", in: window)
        await load("other", "Other", in: window)
        await load("app", "App", in: window)
        let tab = window.selected!
        let past = timed("the menu of the back button") { window.travelMenu(isBack: true) }
        expect(names(past) == ["Other", "Article", "-", "Show Full History"], "the back button lists the pages before, the nearest first \(names(past))")
        choose("Article", in: past)
        await until("choosing one goes there") { tab.title == "Article" && !tab.isLoading }
        expect(names(window.travelMenu(isBack: false)) == ["Other", "App", "-", "Show Full History"], "and the forward button those after \(names(window.travelMenu(isBack: false)))")
        window.go(to: tab.pagesAfter[1], inNewTab: true)
        await until("with Command in a new tab") { window.tabs.count == 2 && window.tabs[1].title == "App" && window.selected === tab }
        window.close(window.tabs[1])

        let buttons = Seen.views(window.root!).compactMap { $0 as? HoldButton }, back = buttons[0], forward = buttons[1], reload = buttons[2]
        var shown: NSMenu?
        for button in buttons { button.show = { shown = $0 } }
        func press(_ type: NSEvent.EventType, _ button: NSView, beside: CGFloat = 0, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: button.convert(NSPoint(x: button.bounds.midX + beside, y: button.bounds.midY), to: nil), modifierFlags: flags,
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(press(.leftMouseUp, forward), atStart: true)
        timed("a click on the forward button") { forward.mouseDown(with: press(.leftMouseDown, forward)) }
        await until("a click goes one page") { tab.title == "Other" && !tab.isLoading && shown == nil }
        NSApp.postEvent(press(.leftMouseUp, back, .command), atStart: true)
        back.mouseDown(with: press(.leftMouseDown, back, .command))
        await until("a click with Command opens it in a new tab") { window.tabs.count == 2 && window.tabs[1].title == "Article" && tab.title == "Other" }
        window.close(window.tabs[1])
        NSApp.postEvent(press(.leftMouseUp, back, beside: 200), atStart: true)
        back.mouseDown(with: press(.leftMouseDown, back))
        expect(shown == nil && tab.title == "Other", "letting go beside the button does nothing")
        let start = CACurrentMediaTime()
        back.mouseDown(with: press(.leftMouseDown, back))
        expect(shown.map { names($0).first == "Article" } == true && !back.isHighlighted, String(format: "holding it for %.2f s opens the menu", CACurrentMediaTime() - start))
        shown = nil
        reload.rightMouseDown(with: press(.rightMouseDown, reload))
        expect(shown.map(names) == ["Reload", "Reload Without Cache", "Empty Cache and Reload"], "a right click does so at once \(shown.map(names) ?? [])")
        back.isOpen = true
        await picture(window, "80-back-pressed")
        back.isOpen = false
        window.go(to: URL(string: "http://127.0.0.1:9/")!)
        await until("a page that cannot be opened") { if case .failed = tab.trouble { true } else { false } }
        expect(names(window.travelMenu(isBack: true)).prefix(2) == ["Other", "Article"], "the page behind the message comes first")
        choose("Other", in: window.travelMenu(isBack: true))
        expect(tab.trouble == nil && tab.title == "Other", "and shows again")
        _ = await js(tab, "for (let i = 0; i < 20; i++) history.pushState(null, '', '/other?' + i)")
        await until("no more than 15 are listed") { window.travelMenu(isBack: true).items.count == 17 }

        // Reload
        await load("cached", "Cached", in: window)
        _ = await js(tab, "document.cookie = 'a=1; max-age=9999'; localStorage.b = 2; await (await caches.open('c')).put('/d', new Response('e'))")
        func asked() -> Int { TestSite.asked["/kept.js"] ?? 0 }
        func fresh(_ run: () -> Void) async {
            _ = await js(tab, "window.old = 1")
            run()
            await until("the page loads again") { await js(tab, "return window.old ?? 0") as? Int == 0 && !tab.isLoading }
        }
        let first = asked()
        await fresh { choose("Reload", in: window.reloadMenu()) }
        expect(asked() == first, "Reload uses the copies it has (\(asked()))")
        await fresh { choose("Reload Without Cache", in: window.reloadMenu()) }
        expect(asked() == first + 1, "Reload Without Cache does not (\(asked()))")
        expect(await js(tab, "return (await caches.keys()).length") as? Int == 1, "but leaves them")
        let types: Set = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
        func records() async -> [String] { await window.profile.store.dataRecords(ofTypes: types).map { "\($0.displayName) \($0.dataTypes.count)" } }
        print("       copies:", await records())
        let clear = CACurrentMediaTime()
        await window.profile.deleteCopies(of: site.host()!)
        print(String(format: "       deleting them took %.0f ms, left:", (CACurrentMediaTime() - clear) * 1000), await records())
        await fresh { choose("Empty Cache and Reload", in: window.reloadMenu()) }
        expect(await js(tab, "return (await caches.keys()).length") as? Int == 0, "Empty Cache and Reload deletes them")
        expect(await js(tab, "return document.cookie + localStorage.b") as? String == "a=12", "and leaves cookies and storage")

        // The address field
        let field = window.omnibox.field
        func addressMenu(_ text: String?) -> NSMenu? {
            board.clearContents()
            if let text { board.setString(text, forType: .string) }
            window.openLocation(nil)
            return field.currentEditor()?.menu(for: press(.rightMouseDown, field))
        }
        let plain = addressMenu(nil).map(names) ?? []
        print("      ", plain.joined(separator: " | "))
        expect(plain == ["Cut", "Copy", "Paste", "Delete", "-", "Select All", "-", "Always Show Full Addresses"], "its menu is short, without Siri and Google")
        let long = addressMenu("Common kestrels are\nbirds of prey that can stand still in the air") ?? NSMenu()
        expect(names(long).contains("Paste and Search for “Common kestrels are birds of prey that…”"), "words can be searched for \(names(long).filter { $0.hasPrefix("Paste") })")
        let address = site.appending(path: "slow").absoluteString
        let go = addressMenu(address) ?? NSMenu()
        expect(names(go).firstIndex(of: "Paste and Go to “\(address)”") == names(go).firstIndex(of: "Paste").map { $0 + 1 }, "and addresses opened")
        choose("Paste and Go to “\(address)”", in: go)
        await until("which goes there") { window.selected?.url?.path() == "/slow" && window.selected?.isLoading == false }
        expect(!window.omnibox.isEditing, "and leaves the field")

        // The page
        guard let (over, page) = await rightClick(on: ".b") else { return expect(false, "a right click opens a menu") }
        over.window.setContentSize(NSSize(width: 1240, height: 820))
        expect(names(page) == ["Reload", "-", "Bookmark This Page", "Save Page As…", "Print…", "-", "View Page Source", "Inspect Element", "-", Bundle.main.infoDictionary!["CFBundleName"] as! String], "the menu of the page is short")
        let rest = page.items.last!.submenu!
        expect(rest.items.isEmpty, "the rest is not made")
        timed("the rest") { rest.delegate?.menuNeedsUpdate?(rest) }
        expect(names(rest).contains("Downloads") && names(rest).contains("Settings…") && dead(rest).isEmpty, "before it is needed")
        let shows = over.selected!, before = TestSite.asked["/article"]
        _ = await js(shows, "document.body.textContent = 'changed'")
        choose("View Page Source", in: page)
        await until("the source opens beside it") { over.tabs.count == 2 && over.selected === over.tabs[1] && over.selected?.isLoading == false && over.selected?.webView?.url != nil }
        let source = over.selected!, text = await js(source, "return document.body.innerText") as? String ?? ""
        expect(text.trimmingCharacters(in: .whitespacesAndNewlines) == TestSite.pages["/article"], "as it was sent, \(text.count) letters")
        expect(TestSite.asked["/article"] == before && source.title == "Source of Article", "without asking the site again")
        NSApp.appearance = NSAppearance(named: .aqua)
        await picture(over, "83-source")
        NSApp.appearance = nil
        over.select(shows)
        await over.sleep([source])
        over.select(source)
        await until("it comes back after sleeping") { source.isReady }
        expect((await js(source, "return document.body.innerText") as? String)?.count == text.count, "with its text")
        expect({ let menu = NSMenu([Command.source.item(for: over)]); return off(menu) }() == ["View Page Source"], "a source has none itself")
        over.duplicate(source)
        await until("it can be duplicated") { over.tabs.count == 3 && over.selected?.isLoading == false && over.selected?.title == "Source of Article" }
        over.go(to: URL(string: "view-source:https://a.example/")!)
        await until("another address shows nothing") { if case .failed = over.selected?.trouble { true } else { false } }
        over.window.close()
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    /// The tabs, one of them on its way to another window, and an empty place in the strip.
    private func tabMenus() async {
        defer { try? FileManager.default.removeItem(at: folder); BrowserWindow.clipboard.releaseGlobally() }
        let (window, board) = windowForClicks()
        // One tab
        expect(["Move Tab to New Window", "Copy Link", "Reload", "Duplicate", "Mute Tab", "Mute Site", "Sleep Tab", "Sleep Other Tabs", "Close Other Tabs", "Close Tabs to the Left", "Close Tabs to the Right"]
            == off(window.menu(for: window.selected!)), "an empty tab alone can do little \(off(window.menu(for: window.selected!)))")
        expect(off(window.stripMenu()) == ["Reopen Closed Tab", "Bookmark All Tabs…"], "and so can the strip \(off(window.stripMenu()))")

        await load("article", "Article", in: window)
        let tab = window.selected!

        // Tabs
        func open(_ count: Int) async {
            for i in 0..<count { window.open(URLRequest(url: site.appending(path: "other").appending(queryItems: [.init(name: "n", value: "\(i)")])), from: nil, select: false) }
            await until("\(count) more tabs load") { window.tabs.allSatisfy { !$0.isLoading } }
        }
        await open(4)
        let four = Array(window.tabs[1...])
        window.pin(four[0], true)
        let menu = timed("the menu of a tab") { window.menu(for: four[1]) }
        print("      ", names(menu).joined(separator: " | "))
        expect(window.tabs.map(\.id) == [four[0], tab, four[1], four[2], four[3]].map(\.id), "a pinned tab and four others")
        expect(off(menu).isEmpty && dead(menu).isEmpty, "in the middle everything can be chosen \(off(menu))")
        expect(off(window.menu(for: tab)) == ["Close Tabs to the Left"] && off(window.menu(for: four[3])) == ["Close Tabs to the Right"], "at the ends all but one")
        choose("New Tab to the Right", in: window.menu(for: tab))
        expect(window.tabs[2] === window.selected && window.selected?.url == nil && window.window.firstResponder === window.omnibox.field.currentEditor(), "a new tab opens beside it, ready for typing")
        window.close(window.selected!)
        choose("Copy Link", in: menu)
        expect(board.string(forType: .string) == four[1].url?.absoluteString, "its link is copied")
        choose("Pin Tab", in: menu)
        expect(four[1].isPinned && item("Unpin Tab", window.menu(for: four[1])) != nil, "it can be pinned")
        window.pin(four[1], false)
        window.move(tab, to: 1)
        choose("Duplicate", in: menu)
        expect(window.tabs.count == 6 && window.selected === window.tabs[3] && window.selected!.isLoading, "and duplicated")
        window.close(window.selected!)
        window.select(tab)
        choose("Sleep Other Tabs", in: window.menu(for: tab))
        await until("the others sleep") { four.allSatisfy(\.isAsleep) }
        expect(off(window.menu(for: tab)).contains("Sleep Other Tabs"), "which can be done once")
        choose("Reload", in: window.menu(for: four[2]))
        await until("one that sleeps is loaded with Reload") { four[2].isReady && window.selected === tab }

        window.select(four[2])
        let order = window.tabs.map(\.id)
        choose("Close Tabs to the Right", in: window.menu(for: tab))
        expect(window.tabs.map(\.id) == [four[0], tab].map(\.id) && window.selected === tab, "those to the right close")
        expect(four[3].webView == nil, "without waking one on the way")
        for _ in 0..<3 { choose("Reopen Closed Tab", in: window.stripMenu()) }
        expect(window.tabs.map(\.id) == order, "and come back one by one \(window.tabs.map(\.id)) \(order)")
        choose("Close Tabs to the Left", in: window.menu(for: four[3]))
        expect(window.tabs.count == 2 && window.tabs[0] === four[0], "those to the left close, but not the pinned one")
        for _ in 0..<3 { window.reopenTab(nil) }
        choose("Close Other Tabs", in: window.menu(for: four[1]))
        expect(window.tabs.map(\.id) == [four[0], four[1]].map(\.id), "all others close")
        for _ in 0..<3 { window.reopenTab(nil) }
        expect(window.tabs.map(\.id) == order, "and are all back \(window.tabs.map(\.id))")
        UserDefaults.standard.register(defaults: ["tabsAtSide": true])
        session.followSettings()
        expect(["New Tab Below", "Close Tabs Above", "Close Tabs Below"].allSatisfy(names(window.menu(for: tab)).contains), "at the side the words fit")
        expect({ let menu = window.stripMenu(); menu.update(); return item("Show Tabs at the Side", menu)?.state == .on }(), "where the strip's menu has a check mark")
        UserDefaults.standard.register(defaults: ["tabsAtSide": false])
        session.followSettings()

        // To a window of its own
        window.select(tab)
        _ = await js(tab, "window.old = 7")
        _ = await js(tab, Self.hum)
        await until("it plays") { tab.sound == .playing }
        let process = tab.process, view = tab.webView
        choose("Move Tab to New Window", in: window.menu(for: tab))
        let other = session.windows[1]
        expect(other.tabs.map(\.id) == [tab.id] && !window.tabs.contains(tab) && tab.owner === other && other.selected === tab, "a tab moves to a window of its own")
        expect(tab.webView === view && view?.window === other.window && tab.process == process, "with the same web view")
        // Longer than it takes to put a closed tab to sleep, which this one was a moment ago.
        try? await Task.sleep(for: .seconds(1))
        expect(await js(tab, "return window.old") as? Int == 7 && tab.sound == .playing && view?.window === other.window, "the page goes on as it was, with its sound")
        await picture(other, "81-moved")
        expect(off(other.menu(for: tab)).contains("Move Tab to New Window"), "alone there, it cannot move again")
        expect(!window.closedTabs.contains(tab) && (window.reopenTab(nil), window.tabs.contains(tab)).1 == false, "and does not count as closed")
        _ = await js(tab, "window.c.close()")
        await window.sleep([four[2]])
        let quiet = window.moveToNewWindow(four[2])!
        await until("one that sleeps wakes there") { four[2].isReady && quiet.selected === four[2] }
        session.storage.flush()
        let kept = try! session.storage.windows()
        expect(kept.count == 3 && kept.flatMap(\.tabs).count(where: { $0.id == tab.id }) == 1 && kept.last?.tabs.first?.id == four[2].id, "so it is on disk \(kept.map { $0.tabs.map(\.id) })")
        expect(session.storage.state(tab: four[2].id) != nil && session.storage.takeError() == nil, "with what brings its page back")
        quiet.window.close()
        other.window.close()
        let hidden = session.newWindow(isPrivate: true)
        hidden.open(URLRequest(url: site.appending(path: "other")), from: nil, select: true)
        let apart = hidden.moveToNewWindow(hidden.selected!)!
        expect(apart.profile === hidden.profile && apart.profile.id == nil, "a private tab stays private")
        apart.window.close()
        hidden.window.close()

        // An empty place in the strip
        let strip = window.stripMenu()
        print("      ", names(strip).joined(separator: " | "))
        expect(dead(strip).isEmpty && off(strip).isEmpty, "every item of the strip can be chosen \(off(strip))")
        choose("Bookmark All Tabs…", in: strip)
        await until("it asks for a name") { window.window.attachedSheet != nil }
        if let sheet = window.window.attachedSheet {
            await picture(sheet, "82-bookmark-all")
            Seen.views(sheet.contentView!).compactMap { $0 as? NSTextField }.first { $0.isEditable }?.stringValue = "Birds"
            sheet.defaultButtonCell?.performClick(nil)
        }
        let core = window.profile.core
        await until("all tabs are in a folder, in their order") { core.bookmarks().map(\.url) == window.tabs.compactMap { $0.url?.absoluteString } && core.bookmarks().allSatisfy { $0.folder == "Birds" } }
        choose("Bookmark All Tabs…", in: strip)
        await until("it asks again") { window.window.attachedSheet != nil }
        if let sheet = window.window.attachedSheet {
            Seen.views(sheet.contentView!).compactMap { $0 as? NSTextField }.first { $0.isEditable }?.stringValue = "Birds"
            sheet.defaultButtonCell?.performClick(nil)
        }
        await until("the same name gives another folder") { Shelf(core.bookmarks()).folders.map(\.name) == ["Birds", "Birds 2"] }
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    /// Sound that nobody hears, at a ten-thousandth of the volume.
    private static let hum = "const c = new AudioContext(), o = c.createOscillator(), g = c.createGain(); g.gain.value = 0.0001; o.connect(g).connect(c.destination); o.start(); c.resume(); window.c = c"

    private func sound() async {
        defer { try? FileManager.default.removeItem(at: folder); BrowserWindow.clipboard.releaseGlobally() }
        let (window, _) = windowForClicks()
        await load("other", "Other", in: window)
        let pinned = window.selected!
        window.pin(pinned, true)
        let tab = window.open(URLRequest(url: self.site.appending(path: "article")), from: nil, select: false)
        for path in ["other", "app"] { window.open(URLRequest(url: self.site.appending(path: path)), from: nil, select: false) }
        let see = Seen(window: window), site = pinned.url!.host()!
        func state(_ tab: Tab) -> Int { tab.webView?.value(forKey: "_mediaMutedState") as? Int ?? -1 }
        func speaker(_ tab: Tab) -> StripButton? { see.item(tab).speaker }
        _ = await js(pinned, Self.hum)
        await until("a pinned tab that plays has a speaker") { speaker(pinned) != nil }
        window.select(tab)
        await until("the tabs load") { window.tabs.allSatisfy { !$0.isLoading } }
        see.settle()
        expect(Tab.canMute && tab.sound == .none && speaker(tab) == nil, "a quiet tab has no speaker, not even a hidden one")
        _ = await js(tab, Self.hum)
        await until("a tab that plays has one") { speaker(tab)?.toolTip == "Mute Tab" }
        see.settle()
        let button = speaker(tab)!, item = see.item(tab)
        expect(!button.frame.intersects(item.closeButton.frame) && item.bounds.contains(button.frame), "beside the close button \(button.frame) \(item.closeButton.frame)")
        expect(item.hitTest(item.convert(NSPoint(x: button.frame.midX, y: button.frame.midY), to: item.superview)) === button, "it can be clicked")
        let tile = see.item(pinned), mark = speaker(pinned)!
        expect(tile.hitTest(tile.convert(NSPoint(x: mark.frame.midX, y: mark.frame.midY), to: tile.superview)) === tile, "but on a pinned tab only the tab can")
        // As in the window that is in front.
        see.strip.isDim = false
        await picture(window, "85-sound")
        button.performClick(nil)
        expect(tab.isMuted && state(tab) == 1 && button.toolTip == "Unmute Tab" && window.selected === tab, "a click mutes the tab")
        choose("Mute Tab", in: window.menu(for: pinned))
        expect(pinned.isSilent, "so does the menu")
        for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            NSApp.appearance = NSAppearance(named: look)
            await picture(window, "86-muted-\(name)")
        }
        UserDefaults.standard.register(defaults: ["tabsAtSide": true])
        session.followSettings()
        await picture(window, "87-muted-side")
        UserDefaults.standard.register(defaults: ["tabsAtSide": false])
        session.followSettings()
        NSApp.appearance = nil
        tab.webView?.load(URLRequest(url: self.site.appending(path: "article")))
        await until("another page in it is muted, too") { tab.title == "Article" && !tab.isLoading && state(tab) == 1 && tab.sound == .muted }
        choose("Unmute Tab", in: window.menu(for: tab))
        choose("Unmute Tab", in: window.menu(for: pinned))
        expect(state(tab) == 0 && state(pinned) == 0, "until it is turned on again")

        choose("Mute Site", in: window.menu(for: tab))
        expect(state(tab) == 1 && state(pinned) == 1 && window.profile.mutedSites == [site], "a whole site can be muted")
        let new = window.open(URLRequest(url: self.site.appending(path: "other")), from: nil, select: false)
        await until("its later tabs are, too") { new.title == "Other" && state(new) == 1 }
        window.close(new)
        expect(window.menu(for: tab).items.contains { $0.title == "Mute Tab" && !$0.isEnabled }, "then there is nothing to mute in the tab")
        let apart = session.newWindow(isPrivate: true)
        apart.go(to: self.site.appending(path: "other"))
        await until("another profile can still be heard") { apart.selected?.title == "Other" && state(apart.selected!) == 0 }
        apart.window.close()
        await window.sleep([pinned])
        window.select(pinned)
        await until("a tab that wakes is still muted") { pinned.isReady && state(pinned) == 1 }
        window.select(tab)
        speaker(tab)?.performClick(nil)
        expect(window.profile.mutedSites.isEmpty && state(tab) == 0 && state(pinned) == 0, "a click on the speaker unmutes the site")
        see.settle()
        await until("and the signs are gone") { speaker(tab) == nil && speaker(pinned) == nil }
        if speaker(tab) == nil { expect(see.item(tab).subviews.count == 3, "with everything that belonged to them") }
        await extensionMenus()
        print(failures == 0 ? "All fine" : "\(failures) wrong")
    }

    /// What extensions add, and what they are told.
    private func extensionMenus() async {
        let path = folder.appending(path: "Menus")
        try! FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        for (name, text) in Self.sample {
            let text = text.replacing("\"tabs\", ", with: "\"tabs\", \"contextMenus\", ").replacing("'onUpdated'", with: "'onUpdated', 'onAttached', 'onDetached'")
            let more = "\nbrowser.contextMenus.create({id: 'block', title: 'Block Element…', contexts: ['page']}); browser.contextMenus.create({id: 'keep', title: 'Keep Tab', contexts: ['tab']})"
                + "\nbrowser.contextMenus.onClicked.addListener((i, t) => events.push(i.menuItemId + t?.index))\ndoes.where = async () => (await browser.tabs.query({})).map(t => [t.windowId, t.index, t.audible, t.mutedInfo?.muted])"
            try! Data((name == "background.js" ? text + more : text).utf8).write(to: path.appending(path: name))
        }
        let window = session.newWindow(), all = window.profile.extensions!
        await all.add(path.path, name: "Checker")
        window.go(to: site.appending(path: "article"))
        let tab = window.selected!
        await until("a page with the extension loads") { await js(tab, "return document.documentElement.dataset.seen") as? String == "yes" }
        window.open(URLRequest(url: site.appending(path: "other")), from: tab, select: false)
        await until("the tab's menu has its item") { names(window.menu(for: tab)).count { $0 == "Keep Tab" } == 1 }
        choose("Keep Tab", in: window.menu(for: tab))
        await until("which reaches it") { await ask(tab, "events").contains("keep0") }
        window.mute(tab, true)
        await until("it knows that the tab is muted") { await ask(tab, "where").contains("0,false,true]") }
        window.mute(tab, false)
        window.moveToNewWindow(tab)
        await until("it is told that the tab moved") { let said = await ask(tab, "events"); return said.contains("onAttached") && said.contains("onDetached") && !said.contains("onRemoved") }
        print("      ", await ask(tab, "where"), await ask(tab, "events"))
        if let (_, page) = await rightClick(on: ".b") {
            expect(names(page).count { $0.contains("Block Element") } == 1, "its item is in the page's menu once")
        } else { expect(false, "a right click opens a menu") }
    }
}

/// Takes one request after the other, however long, and keeps the last.
private enum Inbox {
    static var last = (head: "", body: Data()), status = 200

    static func start() async -> URL {
        let listener = try! NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { c in
            c.start(queue: .main)
            MainActor.assumeIsolated { read(c, Data()) }
        }
        await withCheckedContinuation { done in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume() } }
            listener.start(queue: .main)
        }
        return URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
    }
    private static func read(_ c: NWConnection, _ before: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, _, _ in
            MainActor.assumeIsolated {
                guard let data else { return c.cancel() }
                let all = before + data
                guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return read(c, all) }
                let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
                let length = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                guard all.count - end.upperBound >= length else { return read(c, all) }
                last = (head, all[end.upperBound...])
                c.send(content: Data("HTTP/1.1 \(status) Said\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}".utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
    }
}

/// Pages served from inside the app, so results do not depend on the internet.
private enum TestSite {
    /// More than pages, for the updates.
    static var files: [String: Data] = [:]
    /// How often each was asked for.
    static var asked: [String: Int] = [:]
    static let look = "<style>body{font:16px system-ui;margin:0 auto;max-width:900px;padding:20px} .b{height:160px;border-radius:12px;margin:20px 0}</style>"
    static func blocks(_ n: Int) -> String {
        (0..<n).map { "<h2>Part \($0)</h2><p>\(String(repeating: "Some words about part \($0). ", count: 25))</p><div class=b style='background:hsl(\($0 * 47 % 360) 70% 55%)'></div>" }.joined()
    }
    static let pages = [
        "/article": "<title>Article</title>\(look)<a id=blank target=_blank href=/other>Other</a> <a id=file href=/notes>Notes</a><textarea></textarea>\(blocks(60))",
        "/other": "<title>Other</title><style>body{margin:0;background:#0a7a4a;color:#fff;font:40px system-ui;padding:40px}</style>Another page",
        "/app": "<title>App</title>\(look)<div id=s></div><script>setTimeout(()=>s.innerHTML='Ready',100)</script>",
        "/notes": "Some notes",
        "/secret": "<title>Secret</title>For those who know",
        "/slow": "<title>Slow</title>\(look)\(blocks(9))",
    ]

    static func start(with identity: SecIdentity? = nil) async -> URL {
        var kind = NWParameters.tcp
        if let identity {
            let options = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(options.securityProtocolOptions, sec_identity_create(identity)!)
            kind = NWParameters(tls: options)
        }
        let listener = try! NWListener(using: kind, on: .any)
        listener.newConnectionHandler = { c in
            c.start(queue: .main)
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                MainActor.assumeIsolated {
                    let request = String(decoding: data ?? Data(), as: UTF8.self)
                    if request.hasPrefix("GET /secret"), !request.contains("Basic " + Data("kea:nestor".utf8).base64EncodedString()) {
                        let head = "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"Nest\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        return c.send(content: Data(head.utf8), completion: .contentProcessed { _ in c.cancel() })
                    }
                    let path = request.split(separator: " ").dropFirst().first?.split(separator: "?").first.map(String.init) ?? ""
                    asked[path, default: 0] += 1
                    let body = pages[path].map { Data($0.utf8) } ?? files[path], extra = path == "/notes" ? "Content-Disposition: attachment; filename=notes.txt\r\n" : ""
                    let head = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\n\(extra)Content-Type: text/html; charset=utf-8\r\nContent-Length: \(body?.count ?? 0)\r\nCache-Control: \(path == "/kept.js" ? "max-age=9999" : "no-store")\r\nConnection: close\r\n\r\n"
                    let all = Data(head.utf8) + (body ?? Data())
                    guard path == "/slow" else { return c.send(content: all, completion: .contentProcessed { _ in c.cancel() }) }
                    // Half now, half later.
                    c.send(content: all.prefix(all.count / 2), completion: .idempotent)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { c.send(content: all.suffix(from: all.count / 2), completion: .contentProcessed { _ in c.cancel() }) }
                }
            }
        }
        await withCheckedContinuation { done in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume() } }
            listener.start(queue: .main)
        }
        return URL(string: "\(identity == nil ? "http" : "https")://127.0.0.1:\(listener.port!.rawValue)")!
    }
}
#endif
