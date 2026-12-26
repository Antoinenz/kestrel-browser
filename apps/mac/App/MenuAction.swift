import AppKit

extension NSMenuItem {
    /// An item that knows what it does.
    static func action(_ title: String, file: StaticString = #fileID, line: UInt = #line, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: MenuAction.selector, keyEquivalent: "")
        let action = MenuAction {
            Trail.add(file: file, line: line)
            run()
        }
        item.target = action
        // The item does not keep its target alive.
        item.representedObject = action
        return item
    }

    /// An item with a submenu that is only filled when it opens.
    static func late(_ title: String, _ symbol: String, _ make: @escaping () -> [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(), item = holder(title, symbol, menu), filler = LateFiller(make)
        menu.delegate = filler
        item.representedObject = filler
        return item
    }
}

/// Makes the items of a menu when they are needed.
class Filler: NSObject, NSMenuDelegate {
    private let make: () -> [NSMenuItem]
    init(_ make: @escaping () -> [NSMenuItem]) { self.make = make }
    func menuNeedsUpdate(_ menu: NSMenu) { menu.items = make() }
}
private final class LateFiller: Filler {
    /// Otherwise each key press with Command would make the items, to look for its key among them.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }
}

final class MenuAction: NSObject {
    static let selector = #selector(act)
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func act() { run() }
}
