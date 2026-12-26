import AppKit

/// Keys that belong to the browser are handled before the page sees them. Left alone, AppKit offers every
/// Command key to the focused web view first, which asks the page's process and only then tries the menu.
final class BrowserApplication: NSApplication {
    /// Only these menus go first. Pages may still handle copy, find and the rest themselves.
    /// The menus do the matching, because they know keyboards without Latin letters.
    var firstMenus: [NSMenu] = []

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !event.modifierFlags.isDisjoint(with: [.command, .control]),
           firstMenus.contains(where: { $0.performKeyEquivalent(with: event) }) { return }
        super.sendEvent(event)
    }
    /// Every button, menu item and key of the app comes by here.
    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        if action != MenuAction.selector { Trail.add(action: action) }
        return super.sendAction(action, to: target, from: sender)
    }
}

@main struct Main {
    static func main() {
        // The windows are remembered by the browser itself. With macOS's own way, the app would not start after a crash
        // until someone has answered whether to reopen the windows.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true, "NSQuitAlwaysKeepsWindows": false])
        let app = BrowserApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
