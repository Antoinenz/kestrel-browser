import AppKit

/// Does something when clicked, and has a menu for holding it down or a right click.
final class HoldButton: IconButton {
    var makeMenu: () -> NSMenu = { NSMenu() }
    static let patience = 0.35
    /// The checks only look at the menu, because an open one waits for the user.
    lazy var show: (NSMenu) -> Void = { [unowned self] in open($0) }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if event.modifierFlags.contains(.control) { return show(makeMenu()) }
        highlight(true)
        defer { highlight(false) }
        let late = Date.now.addingTimeInterval(Self.patience)
        var isInside = true
        // Beside the button nothing happens, however long it takes.
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: isInside ? late : .distantFuture, inMode: .eventTracking, dequeue: true) {
            isInside = bounds.contains(convert(next.locationInWindow, from: nil))
            highlight(isInside)
            guard next.type == .leftMouseUp else { continue }
            if isInside { sendAction(action, to: target) }
            return
        }
        show(makeMenu())
    }
    override func rightMouseDown(with event: NSEvent) { if isEnabled { show(makeMenu()) } else { super.rightMouseDown(with: event) } }
    override func accessibilityPerformShowMenu() -> Bool {
        guard isEnabled else { return false }
        show(makeMenu())
        return true
    }
}
