import AppKit

enum MainMenu {
    static func make() -> NSMenu {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""
        let services = NSMenu()
        let app = menu(name, [
            item(String(localized: "About \(name)"), #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            Command.updates.item,
            item(String(localized: "Update Automatically"), #selector(AppDelegate.toggleAutomaticUpdates)),
            .separator(),
            Command.settings.item,
            Command.extensions.item,
            item(String(localized: "Make This the Default Browser…"), #selector(AppDelegate.makeDefault)),
            .separator(),
            .holder(String(localized: "Services"), services),
            .separator(),
            item(String(localized: "Hide \(name)"), #selector(NSApplication.hide(_:)), "h"),
            item(String(localized: "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item(String(localized: "Show All"), #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item(String(localized: "Quit \(name)"), #selector(NSApplication.terminate(_:)), "q"),
        ])
        let file = menu(String(localized: "File"), [
            Command.newTab.item, Command.newWindow.item, Command.newPrivateWindow.item,
            item(String(localized: "Open Location…"), #selector(BrowserWindow.openLocation), "l"),
            .separator(),
            item(String(localized: "Close Tab"), #selector(BrowserWindow.closeTab), "w"),
            item(String(localized: "Close Window"), #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
            .separator(),
            Command.save.item, Command.copyLink.item, Command.downloads.item,
            .separator(),
            Command.importData.item,
            .separator(),
            Command.print.item,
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
            Command.find.item,
            item(String(localized: "Find Next"), #selector(BrowserWindow.findNext), "g"),
            item(String(localized: "Find Previous"), #selector(BrowserWindow.findPrevious), "g", [.command, .shift]),
        ])
        // Zoom In works with and without Shift.
        let plus = item(String(localized: "Zoom In"), #selector(BrowserWindow.zoomIn), "=")
        plus.isHidden = true
        plus.allowsKeyEquivalentWhenHidden = true
        let page = menu(String(localized: "Page"), [
            Command.back.item, Command.forward.item, Command.reload.item,
            item(String(localized: "Stop"), #selector(BrowserWindow.stopPage), "."),
            .separator(),
            item(String(localized: "Zoom In"), #selector(BrowserWindow.zoomIn), "+"),
            plus,
            item(String(localized: "Zoom Out"), #selector(BrowserWindow.zoomOut), "-"),
            item(String(localized: "Actual Size"), #selector(BrowserWindow.zoomReset), "0"),
            .separator(),
            Command.inspector.item,
        ])
        let history = live(String(localized: "History")) {
            [Command.history.item, Command.reopenTab.item] + (AppDelegate.shared?.front?.historyItems ?? []) + [.separator(), Command.deleteData.item]
        }
        let bookmarks = live(String(localized: "Bookmarks")) {
            [Command.bookmark.item, Command.bookmarks.item] + (AppDelegate.shared?.front?.bookmarkItems ?? [])
        }
        let profiles = live(String(localized: "Profiles")) { AppDelegate.shared?.profileItems ?? [] }
        let numbers = (1...9).map { n in
            let one = item(n == 9 ? String(localized: "Last Tab") : String(localized: "Tab \(n)"), #selector(BrowserWindow.selectNumber), "\(n)")
            one.tag = n
            return one
        }
        let tabs = menu(String(localized: "Tabs"), [
            item(String(localized: "Next Tab"), #selector(BrowserWindow.nextTab), "\t", .control),
            item(String(localized: "Previous Tab"), #selector(BrowserWindow.previousTab), "\u{19}", [.control, .shift]),
            Command.duplicateTab.item, Command.pinTab.item,
            .separator(),
            Command.sleepTab.item, Command.sleepOthers.item,
            .separator(),
            item(String(localized: "Show Tabs at the Side"), #selector(AppDelegate.toggleSideTabs)),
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
        let help = menu(String(localized: "Help"), [Command.changes.item, Command.problem.item])
        NSApp.helpMenu = help
        let bar = NSMenu()
        for menu in [app, file, edit, page, history, bookmarks, profiles, tabs, window, help] { bar.addItem(.holder(menu.title, menu)) }
        return bar
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = flags
        return item
    }
    /// A menu does not keep its delegate alive, so they are kept here.
    private static var fillers: [Filler] = []
    private static func live(_ title: String, _ make: @escaping () -> [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title), filler = Filler(make)
        fillers.append(filler)
        menu.delegate = filler
        return menu
    }
    private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.items = items
        return menu
    }
}

/// Makes the items of a menu in the menu bar when they are needed.
private final class Filler: NSObject, NSMenuDelegate {
    private let make: () -> [NSMenuItem]
    init(_ make: @escaping () -> [NSMenuItem]) { self.make = make }
    func menuNeedsUpdate(_ menu: NSMenu) { menu.items = make() }
}
