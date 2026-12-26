import AppKit
import BrowserCore

/// What the user can choose. Kept by macOS under these names; the settings window writes them (SettingsWindow.swift).
enum Settings {
    enum Look: String, CaseIterable { case system, light, dark }

    /// Called once, before anything reads them.
    static func start() {
        UserDefaults.standard.register(defaults: [
            "restoresTabs": true, "holdsToQuit": true, "syncsBookmarks": true, "syncsHistory": true, "searchEngine": "duckduckgo", "updatesAutomatically": true, "suggestsSearches": true, "suggestsHistory": true,
            "showsWholeAddress": false, "showsStar": true, "showsExtensions": true, "showsProfile": true, "showsLinks": true, "showsOutline": true, "showsSites": true, "tabsAtSide": false, "sideWidth": 200, "look": Look.system.rawValue,
        ])
        dress()
        chooseEngine()
    }

    /// What it is called.
    private(set) static var engine = ""
    static func chooseEngine() {
        func text(_ name: String) -> String { UserDefaults.standard.string(forKey: name) ?? "" }
        engine = chooseSearchEngine(id: text("searchEngine"), results: text("searchAddress"), suggestions: text("suggestionsAddress"))
    }

    static func dress() {
        NSApp.appearance = switch Look(rawValue: UserDefaults.standard.string(forKey: "look") ?? "") {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        default: nil
        }
    }

    /// Whether ⌘Q has to be held down.
    static var holdsToQuit: Bool { flag("holdsToQuit") }
    static var restoresTabs: Bool { flag("restoresTabs") }
    static var updatesAutomatically: Bool {
        get { flag("updatesAutomatically") }
        set { UserDefaults.standard.set(newValue, forKey: "updatesAutomatically") }
    }
    static var syncsBookmarks: Bool { flag("syncsBookmarks") }
    static var syncsHistory: Bool { flag("syncsHistory") }
    static var suggestsSearches: Bool { flag("suggestsSearches") }
    static var suggestsHistory: Bool { flag("suggestsHistory") }
    static var showsWholeAddress: Bool {
        get { flag("showsWholeAddress") }
        set { UserDefaults.standard.set(newValue, forKey: "showsWholeAddress") }
    }
    static var showsStar: Bool { flag("showsStar") }
    static var showsExtensions: Bool { flag("showsExtensions") }
    static var showsProfile: Bool { flag("showsProfile") }
    /// Where the link under the pointer leads.
    static var showsLinks: Bool { flag("showsLinks") }
    /// A thin line around the page.
    static var showsOutline: Bool { flag("showsOutline") }
    /// On new tabs.
    static var showsSites: Bool { flag("showsSites") }
    static var hasTabsAtSide: Bool {
        get { flag("tabsAtSide") }
        set { UserDefaults.standard.set(newValue, forKey: "tabsAtSide") }
    }
    static var sideWidth: CGFloat {
        get { UserDefaults.standard.double(forKey: "sideWidth") }
        set { UserDefaults.standard.set(newValue, forKey: "sideWidth") }
    }
    static var downloads: URL {
        UserDefaults.standard.string(forKey: "downloads").map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }
    private static func flag(_ name: String) -> Bool { UserDefaults.standard.bool(forKey: name) }
}
