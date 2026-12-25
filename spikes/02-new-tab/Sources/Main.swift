import AppKit
import WebKit

/// Keys that belong to the browser are handled before the page sees them. Left alone, AppKit offers every
/// Command key to the focused web view first, which asks the page's process and only then tries the menu.
@MainActor final class KestrelApplication: NSApplication {
    static var browserKeysFirst = true
    static let reserved = NSEvent.ModifierFlags([.command, .control])

    override func sendEvent(_ event: NSEvent) {
        if Self.browserKeysFirst, event.type == .keyDown, !event.modifierFlags.isDisjoint(with: Self.reserved),
           let item = reservedItem(for: event), let action = item.action {
            sendAction(action, to: item.target, from: item)
            return
        }
        super.sendEvent(event)
    }

    /// Only the Tabs menu is reserved. Pages may still handle copy, find and the rest themselves.
    private func reservedItem(for event: NSEvent) -> NSMenuItem? {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        return mainMenu?.item(withTitle: "Tabs")?.submenu?.items.first {
            !$0.keyEquivalent.isEmpty && $0.keyEquivalentModifierMask == flags && $0.keyEquivalent == event.charactersIgnoringModifiers?.lowercased()
        }
    }
}

@main struct Main {
    @MainActor static func main() {
        let app = KestrelApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var browser: BrowserWindow!
    let args = Array(CommandLine.arguments.dropFirst())

    func applicationDidFinishLaunching(_ notification: Notification) {
        let check = args.first { $0.hasPrefix("--check") }
        // Only the typing check needs the keyboard. The others stay out of the way.
        let needsFocus = check == nil || check == "--check-typing"
        NSApp.setActivationPolicy(needsFocus ? .regular : .accessory)
        browser = BrowserWindow(dataStore: check == nil ? .default() : .nonPersistent())
        NSApp.mainMenu = menu()
        if needsFocus { browser.window.makeKeyAndOrderFront(nil); NSApp.activate() } else { browser.window.orderFrontRegardless() }
        guard let check else { return }
        Task {
            let checks = Checks(browser: browser)
            switch check {
            case "--check-typing": await checks.typing()
            case "--check-core": checks.bridge()
            case "--check-webview": await checks.webViews()
            default: print("unknown check")
            }
            exit(0)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func menu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String, NSEvent.ModifierFlags)], target: AnyObject? = nil) -> NSMenu {
            let menu = NSMenu(title: title)
            for (name, action, key, flags) in items {
                let item = menu.addItem(withTitle: name, action: action, keyEquivalent: key)
                item.keyEquivalentModifierMask = flags
                item.target = target
            }
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        _ = add("Kestrel Spike 2", [("Quit", #selector(NSApplication.terminate(_:)), "q", .command)])
        _ = add("Edit", [("Undo", Selector(("undo:")), "z", .command), ("Cut", #selector(NSText.cut(_:)), "x", .command),
                         ("Copy", #selector(NSText.copy(_:)), "c", .command), ("Paste", #selector(NSText.paste(_:)), "v", .command),
                         ("Select All", #selector(NSText.selectAll(_:)), "a", .command)])
        _ = add("Page", [("Reload", #selector(BrowserWindow.reloadPage(_:)), "r", .command),
                         ("Back", #selector(BrowserWindow.goBack(_:)), "[", .command),
                         ("Forward", #selector(BrowserWindow.goForward(_:)), "]", .command)], target: browser)
        let tabs = add("Tabs", [("New Tab", #selector(BrowserWindow.newTab(_:)), "t", .command),
                                ("Close Tab", #selector(BrowserWindow.closeTab(_:)), "w", .command),
                                ("Reopen Closed Tab", #selector(BrowserWindow.reopenTab(_:)), "t", [.command, .shift]),
                                ("Open Location", #selector(BrowserWindow.openLocation(_:)), "l", .command),
                                ("Next Tab", #selector(BrowserWindow.nextTab(_:)), "\t", .control),
                                ("Previous Tab", #selector(BrowserWindow.previousTab(_:)), "\u{19}", [.control, .shift])], target: browser)
        for n in 1...9 {
            let item = tabs.addItem(withTitle: n == 9 ? "Last Tab" : "Tab \(n)", action: #selector(BrowserWindow.selectNumber(_:)), keyEquivalent: "\(n)")
            item.target = browser
            item.tag = n
        }
        return main
    }
}
