import AppKit

/// ⌘Q has to be held down for a moment, because it is right beside ⌘W. The settings turn this off.
enum HoldToQuit {
    static let time = 0.8

    /// Says what to do, and returns once the keys are up. True if they were down long enough.
    static func isMeant(by press: NSEvent) -> Bool {
        let sign = HoldSign(over: NSApp.keyWindow ?? NSApp.mainWindow)
        sign.show(for: time)
        let isLong = !isLetGo(press, before: .now.addingTimeInterval(time))
        // Or the app that comes to the front next would get the same keys, and quit as well.
        while isLong, NSApp.isActive, !isLetGo(press, before: .now.addingTimeInterval(0.2)) {}
        sign.hide(after: isLong ? 0 : 0.9)
        return isLong
    }
    private static func isLetGo(_ press: NSEvent, before late: Date) -> Bool {
        while let next = NSApp.nextEvent(matching: [.keyDown, .keyUp, .flagsChanged], until: late, inMode: .eventTracking, dequeue: true) {
            if next.type == .keyUp && next.keyCode == press.keyCode || next.type == .flagsChanged && !next.modifierFlags.contains(.command) { return true }
        }
        return false
    }
}

/// `Hold ⌘Q to quit`, with a line that fills up. Never takes the keyboard.
private final class HoldSign: NSPanel {
    private let line = CALayer()

    init(over window: NSWindow?) {
        let size = NSSize(width: 230, height: 64), around = window?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        super.init(contentRect: NSRect(x: around.midX - size.width / 2, y: around.midY - size.height / 2, width: size.width, height: size.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        (isReleasedWhenClosed, isOpaque, backgroundColor, ignoresMouseEvents, level) = (false, false, .clear, true, .popUpMenu)
        let back = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        (back.material, back.state) = (.hudWindow, .active)
        back.wantsLayer = true
        back.layer?.cornerRadius = 16
        back.layer?.masksToBounds = true
        let label = NSTextField(labelWithString: String(localized: "Hold ⌘Q to quit"))
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 26, width: size.width, height: 20)
        back.addSubview(label)
        line.frame = CGRect(x: 0, y: 0, width: size.width, height: 4)
        line.anchorPoint = .zero
        line.position = .zero
        line.backgroundColor = NSColor.controlAccentColor.cgColor
        back.layer?.addSublayer(line)
        contentView = back
    }

    func show(for time: Double) {
        orderFrontRegardless()
        let grow = CABasicAnimation(keyPath: "bounds.size.width")
        (grow.fromValue, grow.duration) = (0, time)
        line.add(grow, forKey: nil)
    }
    func hide(after time: Double) {
        if time > 0 {
            line.removeAllAnimations()
            line.isHidden = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { self.close() }
    }
}
