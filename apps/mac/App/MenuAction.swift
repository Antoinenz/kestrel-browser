import AppKit

extension NSMenuItem {
    /// An item that knows what it does.
    static func action(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(MenuAction.act), keyEquivalent: "")
        let action = MenuAction(run)
        item.target = action
        // The item does not keep its target alive.
        item.representedObject = action
        return item
    }
}

private final class MenuAction: NSObject {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func act() { run() }
}
