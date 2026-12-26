import AppKit

/// Something the user can do. The menu bar, the menu button and the context menus all take it from here, so names and
/// keys are the same everywhere.
struct Command {
    let title: String, symbol: String, action: Selector
    var key = "", flags: NSEvent.ModifierFlags = .command

    /// Plain, for the menu bar. Goes to whatever is in front.
    var item: NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = flags
        return item
    }
    /// With a picture, for menus that belong to one window, which may not be the one in front.
    func item(for browser: BrowserWindow) -> NSMenuItem {
        let item = item
        item.target = browser.responds(to: action) ? browser : NSApp.delegate
        item.image = .menu(symbol)
        return item
    }
}

extension NSImage {
    static func menu(_ symbol: String) -> NSImage? { NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
}

extension Command {
    // Tabs and windows
    static var newTab: Self { .init(title: String(localized: "New Tab"), symbol: "plus.square", action: #selector(BrowserWindow.newTab), key: "t") }
    static var newWindow: Self { .init(title: String(localized: "New Window"), symbol: "macwindow.badge.plus", action: #selector(AppDelegate.newWindow), key: "n") }
    static var newPrivateWindow: Self { .init(title: String(localized: "New Private Window"), symbol: "hand.raised", action: #selector(AppDelegate.newPrivateWindow), key: "n", flags: [.command, .shift]) }
    static var reopenTab: Self { .init(title: String(localized: "Reopen Closed Tab"), symbol: "arrow.uturn.backward", action: #selector(BrowserWindow.reopenTab), key: "t", flags: [.command, .shift]) }
    static var duplicateTab: Self { .init(title: String(localized: "Duplicate Tab"), symbol: "plus.square.on.square", action: #selector(BrowserWindow.duplicateTab)) }
    static var pinTab: Self { .init(title: String(localized: "Pin Tab"), symbol: "pin", action: #selector(BrowserWindow.pinTab)) }
    static var sideTabs: Self { .init(title: String(localized: "Show Tabs at the Side"), symbol: "sidebar.leading", action: #selector(AppDelegate.toggleSideTabs)) }
    static var sleepTab: Self { .init(title: String(localized: "Sleep Tab"), symbol: "moon", action: #selector(BrowserWindow.sleepTab), key: "s", flags: [.command, .option]) }
    static var sleepOthers: Self { .init(title: String(localized: "Sleep Other Tabs"), symbol: "moon.stars", action: #selector(BrowserWindow.sleepOthers), key: "s", flags: [.command, .option, .shift]) }

    // The page
    static var back: Self { .init(title: String(localized: "Back"), symbol: "arrow.backward", action: #selector(BrowserWindow.pageBack), key: "[") }
    static var forward: Self { .init(title: String(localized: "Forward"), symbol: "arrow.forward", action: #selector(BrowserWindow.pageForward), key: "]") }
    static var reload: Self { .init(title: String(localized: "Reload"), symbol: "arrow.clockwise", action: #selector(BrowserWindow.reloadPage), key: "r") }
    static var reloadFresh: Self { .init(title: String(localized: "Reload Without Cache"), symbol: "arrow.clockwise.circle", action: #selector(BrowserWindow.reloadFresh), key: "r", flags: [.command, .shift]) }
    static var find: Self { .init(title: String(localized: "Find in Page…"), symbol: "magnifyingglass", action: #selector(BrowserWindow.findInPage), key: "f") }
    static var print: Self { .init(title: String(localized: "Print…"), symbol: "printer", action: #selector(BrowserWindow.printPage), key: "p") }
    static var save: Self { .init(title: String(localized: "Save Page As…"), symbol: "square.and.arrow.down", action: #selector(BrowserWindow.savePage), key: "s") }
    static var copyLink: Self { .init(title: String(localized: "Copy Link"), symbol: "link", action: #selector(BrowserWindow.copyLink), key: "c", flags: [.command, .shift]) }
    static var bookmark: Self { .init(title: String(localized: "Bookmark This Page"), symbol: "star", action: #selector(BrowserWindow.bookmarkPage), key: "d") }
    static var bookmarkAll: Self { .init(title: String(localized: "Bookmark All Tabs…"), symbol: "star.square.on.square", action: #selector(BrowserWindow.bookmarkAll)) }
    static var source: Self { .init(title: String(localized: "View Page Source"), symbol: "chevron.left.forwardslash.chevron.right", action: #selector(BrowserWindow.viewSource), key: "u", flags: [.command, .option]) }
    static var inspector: Self { .init(title: String(localized: "Web Inspector"), symbol: "hammer", action: #selector(BrowserWindow.showInspector), key: "i", flags: [.command, .option]) }

    // The browser
    static var history: Self { .init(title: String(localized: "Show Full History"), symbol: "clock", action: #selector(AppDelegate.showHistory), key: "y") }
    static var bookmarks: Self { .init(title: String(localized: "Show All Bookmarks"), symbol: "star.square.on.square", action: #selector(AppDelegate.showBookmarks), key: "b", flags: [.command, .option]) }
    static var importData: Self { .init(title: String(localized: "Import from Another Browser…"), symbol: "square.and.arrow.down.on.square", action: #selector(AppDelegate.showImport)) }
    static var downloads: Self { .init(title: String(localized: "Open Downloads Folder"), symbol: "folder", action: #selector(AppDelegate.openDownloads), key: "l", flags: [.command, .option]) }
    static var extensions: Self { .init(title: String(localized: "Extensions…"), symbol: "puzzlepiece.extension", action: #selector(AppDelegate.showExtensions)) }
    static var newProfile: Self { .init(title: String(localized: "New Profile…"), symbol: "person.badge.plus", action: #selector(AppDelegate.newProfile)) }
    static var profiles: Self { .init(title: String(localized: "Edit Profiles…"), symbol: "person.2", action: #selector(AppDelegate.showProfiles)) }
    static var deleteData: Self { .init(title: String(localized: "Delete Browsing Data…"), symbol: "trash", action: #selector(BrowserWindow.deleteData), key: "\u{8}", flags: [.command, .shift]) }
    static var settings: Self { .init(title: String(localized: "Settings…"), symbol: "gearshape", action: #selector(AppDelegate.showSettings), key: ",") }
    static var updates: Self { .init(title: String(localized: "Check for Updates…"), symbol: "arrow.triangle.2.circlepath", action: #selector(AppDelegate.checkForUpdates)) }
    static var changes: Self { .init(title: String(localized: "What’s New"), symbol: "sparkles", action: #selector(AppDelegate.showChanges)) }
    static var problem: Self { .init(title: String(localized: "Report a Problem…"), symbol: "exclamationmark.bubble", action: #selector(AppDelegate.reportProblem)) }
}

extension NSMenu {
    convenience init(_ items: [NSMenuItem]) {
        self.init()
        self.items = items
    }
    /// macOS adds Siri, Writing Tools, AutoFill and services to some menus when they open.
    func leaveOutSystemItems() {
        allowsContextMenuPlugIns = false
        automaticallyInsertsWritingToolsItems = false
    }
}
extension NSMenuItem {
    /// Gives it a picture that tells it from others, such as the icon of a site. macOS 27 leaves out all pictures in
    /// menus except these.
    func show(_ picture: NSImage?) {
        image = picture
        if #available(macOS 27, *) { preferredImageVisibility = .visible }
    }
    /// An item that opens another menu.
    static func holder(_ title: String, _ symbol: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = .menu(symbol)
        item.submenu = menu
        return item
    }
    static func holder(_ title: String, _ menu: NSMenu) -> NSMenuItem { holder(title, "", menu) }
}
