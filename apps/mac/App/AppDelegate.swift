import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var session: Session!
    private let updater = Updater()
    private var opensAgain = false
    private var sleeper: Sleeper?
    /// Links that other apps sent before the windows were there.
    private var waiting: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) { NSApp.mainMenu = MainMenu.make() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let check = CommandLine.arguments.first(where: { $0.hasPrefix("--check") }) {
            // Checks stay behind every other window and never take the keyboard.
            NSApp.setActivationPolicy(.accessory)
            return Checks.start(check)
        }
        #endif
        let folder = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "browser")
        guard let session = open(folder) else { return NSApp.terminate(nil) }
        self.session = session
        if !session.restore() { session.newWindow() }
        sleeper = Sleeper(session: session)
        updater?.start()
        open(waiting)
        waiting = []
        NSApp.activate()
    }

    /// A damaged database must not keep the browser from opening, and must not be thrown away unasked.
    private func open(_ folder: URL) -> Session? {
        do { return try Session(folder: folder, updater: updater) } catch {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = String(localized: "Your tabs and history can’t be read")
            alert.informativeText = String(localized: "You can start with empty ones. The old file is kept beside the new one.") + "\n\n" + "\(error)"
            alert.addButton(withTitle: String(localized: "Quit"))
            alert.addButton(withTitle: String(localized: "Start Empty"))
            guard alert.runModal() == .alertSecondButtonReturn else { return nil }
            let stamp = Int(Date.now.timeIntervalSince1970)
            for ending in ["", "-wal", "-shm"] {
                let file = folder.appending(path: "browser.db" + ending)
                try? FileManager.default.moveItem(at: file, to: folder.appending(path: "browser-old-\(stamp).db" + ending))
            }
            return try? Session(folder: folder, updater: updater)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if session == nil { waiting += urls } else { open(urls) }
    }
    private func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Links from other apps never go to a private window.
        let window = session.front.flatMap { $0.profile.id == nil ? nil : $0 } ?? session.newWindow()
        for url in urls {
            if let tab = window.selected, tab.url == nil { window.go(to: url) } else { window.open(URLRequest(url: url), from: nil, select: true) }
        }
        window.window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if session?.windows.isEmpty == true { session.newWindow() }
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session else { return .terminateNow }
        Task {
            await session.finish()
            do {
                if Updater.isAutomatic || opensAgain { try updater?.install(mayAsk: opensAgain) }
            } catch where opensAgain {
                // The user is waiting for it. Otherwise the next time will do.
                tell(String(localized: "The update did not work"), error.localizedDescription)
            } catch {}
            if opensAgain { try? updater?.openAfterQuitting() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: Updates

    @objc func checkForUpdates(_ sender: Any?) {
        Task {
            do {
                try await updater?.look()
                if let release = updater?.ready?.release { offer(release) } else {
                    tell(String(localized: "You have the newest version"), Self.version)
                }
            } catch { tell(String(localized: "Looking for updates did not work"), error.localizedDescription) }
        }
    }
    private func offer(_ release: Updater.Release) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Version \(release.version) is ready")
        alert.informativeText = [release.notes, String(localized: "Your tabs come back after relaunching.")].filter { !$0.isEmpty }.joined(separator: "\n\n")
        alert.addButton(withTitle: String(localized: "Relaunch Now"))
        alert.addButton(withTitle: String(localized: "Later"))
        if alert.runModal() == .alertFirstButtonReturn { relaunchToUpdate(nil) }
    }
    @objc func relaunchToUpdate(_ sender: Any?) {
        if let loss = session.unfinished {
            let alert = NSAlert()
            alert.messageText = String(localized: "Relaunch now?")
            alert.informativeText = loss
            alert.addButton(withTitle: String(localized: "Relaunch"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        opensAgain = true
        NSApp.terminate(nil)
    }
    @objc func showNews(_ sender: Any?) {
        guard let release = updater?.ready?.release else { return }
        tell(String(localized: "New in version \(release.version)"), release.notes)
    }
    @objc func toggleAutomaticUpdates(_ sender: Any?) { Updater.isAutomatic.toggle() }

    private func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
    private static let version: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        return String(localized: "Version \(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))")
    }()

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleAutomaticUpdates):
            item.state = Updater.isAutomatic ? .on : .off
            return updater != nil
        case #selector(checkForUpdates): return updater != nil
        default: return true
        }
    }

    // MARK: Menu actions that need no window

    @objc func newWindow(_ sender: Any?) { session.newWindow() }
    @objc func newPrivateWindow(_ sender: Any?) { session.newWindow(isPrivate: true) }
    /// These get here only when no window is open.
    @objc func newTab(_ sender: Any?) { session.newWindow() }
    @objc func openLocation(_ sender: Any?) { session.newWindow() }
    @objc func makeDefault(_ sender: Any?) {
        // macOS asks the user itself. Both kinds of address go together in its question.
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http") { _ in }
    }
}
