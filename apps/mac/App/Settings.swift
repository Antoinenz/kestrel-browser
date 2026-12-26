import AppKit

/// What the user can choose. Kept by macOS under these names; the settings window writes them (SettingsWindow.swift).
enum Settings {
    enum Look: String, CaseIterable { case system, light, dark }

    /// Called once, before anything reads them.
    static func start() {
        UserDefaults.standard.register(defaults: [
            "restoresTabs": true, "updatesAutomatically": true, "suggestsSearches": true, "suggestsHistory": true,
            "showsWholeAddress": false, "showsStar": true, "showsExtensions": true, "showsProfile": true, "showsLinks": true, "showsOutline": true, "showsSites": true, "tabsAtSide": false, "sideWidth": 200, "look": Look.system.rawValue,
        ])
        dress()
    }
    static func dress() {
        NSApp.appearance = switch Look(rawValue: UserDefaults.standard.string(forKey: "look") ?? "") {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        default: nil
        }
    }

    static var restoresTabs: Bool { flag("restoresTabs") }
    static var updatesAutomatically: Bool {
        get { flag("updatesAutomatically") }
        set { UserDefaults.standard.set(newValue, forKey: "updatesAutomatically") }
    }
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
