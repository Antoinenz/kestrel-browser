import AppKit
import WebKit

/// Keys that belong to the browser are handled before the page sees them. Left alone, AppKit offers every
/// Command key to the focused web view first, which asks the page's process and only then tries the menu.
@MainActor final class BrowserApplication: NSApplication {
    /// Only the tabs menu goes first. Pages may still handle copy, find and the rest themselves.
    /// The menu does the matching, because it knows keyboards without Latin letters.
    weak var tabsMenu: NSMenu?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !event.modifierFlags.isDisjoint(with: [.command, .control]),
           tabsMenu?.performKeyEquivalent(with: event) == true { return }
        super.sendEvent(event)
    }
}

@main struct Main {
    @MainActor static func main() {
        let app = BrowserApplication.shared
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
        // Checks stay behind every other window and never take the keyboard, apart from the one about keys.
        let needsFocus = check == nil || check == "--check-keys"
        NSApp.setActivationPolicy(needsFocus ? .regular : .accessory)
        browser = BrowserWindow(dataStore: check == nil ? .default() : .nonPersistent())
        NSApp.mainMenu = menu()
        if needsFocus { browser.window.makeKeyAndOrderFront(nil); NSApp.activate() } else { browser.window.orderBack(nil) }
        guard let check else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            let checks = Checks(browser: browser)
            switch check {
            case "--check-state": await checks.state()
            case "--check-wake": await checks.wake()
            case "--check-newtab": await checks.newTab()
            case "--check-keys": await checks.keys()
            case "--check-sites": await checks.sites()
            case "--check-look": await checks.look()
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
        _ = add("Kestrel Spike 3", [("Quit", #selector(NSApplication.terminate(_:)), "q", .command)])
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
                                ("Previous Tab", #selector(BrowserWindow.previousTab(_:)), "\u{19}", [.control, .shift]),
                                ("Sleep Tab", #selector(BrowserWindow.sleepTab(_:)), "s", [.command, .option]),
                                ("Sleep Other Tabs", #selector(BrowserWindow.sleepOthers(_:)), "s", [.command, .option, .shift])], target: browser)
        (NSApp as? BrowserApplication)?.tabsMenu = tabs
        for n in 1...9 {
            let item = tabs.addItem(withTitle: n == 9 ? "Last Tab" : "Tab \(n)", action: #selector(BrowserWindow.selectNumber(_:)), keyEquivalent: "\(n)")
            item.target = browser
            item.tag = n
        }
        return main
    }
}
