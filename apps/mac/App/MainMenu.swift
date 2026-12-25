import AppKit

enum MainMenu {
    static func make() -> NSMenu {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""
        let services = NSMenu()
        let app = menu(name, [
            item(String(localized: "About \(name)"), #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            item(String(localized: "Check for Updates…"), #selector(AppDelegate.checkForUpdates)),
            item(String(localized: "Update Automatically"), #selector(AppDelegate.toggleAutomaticUpdates)),
            .separator(),
            item(String(localized: "Make This the Default Browser…"), #selector(AppDelegate.makeDefault)),
            .separator(),
            holder(String(localized: "Services"), services),
            .separator(),
            item(String(localized: "Hide \(name)"), #selector(NSApplication.hide(_:)), "h"),
            item(String(localized: "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item(String(localized: "Show All"), #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item(String(localized: "Quit \(name)"), #selector(NSApplication.terminate(_:)), "q"),
        ])
        let file = menu(String(localized: "File"), [
            item(String(localized: "New Tab"), #selector(BrowserWindow.newTab), "t"),
            item(String(localized: "New Window"), #selector(AppDelegate.newWindow), "n"),
            item(String(localized: "New Private Window"), #selector(AppDelegate.newPrivateWindow), "n", [.command, .shift]),
            item(String(localized: "Reopen Closed Tab"), #selector(BrowserWindow.reopenTab), "t", [.command, .shift]),
            item(String(localized: "Open Location…"), #selector(BrowserWindow.openLocation), "l"),
            .separator(),
            item(String(localized: "Close Tab"), #selector(BrowserWindow.closeTab), "w"),
            item(String(localized: "Close Window"), #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
        ])
        let edit = menu(String(localized: "Edit"), [
            item(String(localized: "Undo"), Selector(("undo:")), "z"),
            item(String(localized: "Redo"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item(String(localized: "Cut"), #selector(NSText.cut(_:)), "x"),
            item(String(localized: "Copy"), #selector(NSText.copy(_:)), "c"),
            item(String(localized: "Paste"), #selector(NSText.paste(_:)), "v"),
            item(String(localized: "Paste and Match Style"), #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
            item(String(localized: "Select All"), #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item(String(localized: "Find in Page…"), #selector(BrowserWindow.findInPage), "f"),
            item(String(localized: "Find Next"), #selector(BrowserWindow.findNext), "g"),
            item(String(localized: "Find Previous"), #selector(BrowserWindow.findPrevious), "g", [.command, .shift]),
        ])
        // Zoom In works with and without Shift.
        let plus = item(String(localized: "Zoom In"), #selector(BrowserWindow.zoomIn), "=")
        plus.isHidden = true
        plus.allowsKeyEquivalentWhenHidden = true
        let page = menu(String(localized: "Page"), [
            item(String(localized: "Back"), #selector(BrowserWindow.pageBack), "["),
            item(String(localized: "Forward"), #selector(BrowserWindow.pageForward), "]"),
            item(String(localized: "Reload"), #selector(BrowserWindow.reloadPage), "r"),
            item(String(localized: "Stop"), #selector(BrowserWindow.stopPage), "."),
            .separator(),
            item(String(localized: "Zoom In"), #selector(BrowserWindow.zoomIn), "+"),
            plus,
            item(String(localized: "Zoom Out"), #selector(BrowserWindow.zoomOut), "-"),
            item(String(localized: "Actual Size"), #selector(BrowserWindow.zoomReset), "0"),
            .separator(),
            item(String(localized: "Print…"), #selector(BrowserWindow.printPage), "p"),
        ])
        let numbers = (1...9).map { n in
            let one = item(n == 9 ? String(localized: "Last Tab") : String(localized: "Tab \(n)"), #selector(BrowserWindow.selectNumber), "\(n)")
            one.tag = n
            return one
        }
        let tabs = menu(String(localized: "Tabs"), [
            item(String(localized: "Next Tab"), #selector(BrowserWindow.nextTab), "\t", .control),
            item(String(localized: "Previous Tab"), #selector(BrowserWindow.previousTab), "\u{19}", [.control, .shift]),
            item(String(localized: "Pin Tab"), #selector(BrowserWindow.pinTab)),
            .separator(),
            item(String(localized: "Sleep Tab"), #selector(BrowserWindow.sleepTab), "s", [.command, .option]),
            item(String(localized: "Sleep Other Tabs"), #selector(BrowserWindow.sleepOthers), "s", [.command, .option, .shift]),
            .separator(),
        ] + numbers)
        let window = menu(String(localized: "Window"), [
            item(String(localized: "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"),
            item(String(localized: "Zoom"), #selector(NSWindow.performZoom(_:))),
            item(String(localized: "Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            .separator(),
            item(String(localized: "Bring All to Front"), #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.servicesMenu = services
        NSApp.windowsMenu = window
        (NSApp as? BrowserApplication)?.firstMenus = [file, tabs]
        let bar = NSMenu()
        for menu in [app, file, edit, page, tabs, window] { bar.addItem(holder(menu.title, menu)) }
        return bar
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = flags
        return item
    }
    private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.items = items
        return menu
    }
    private static func holder(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
