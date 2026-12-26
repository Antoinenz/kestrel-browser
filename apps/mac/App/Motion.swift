import AppKit

/// Movement is only a picture. Views are at their final place before any of it starts, and macOS's render server draws it, so it
/// goes on while the app is busy and never holds up typing.
enum Motion {
    enum Amount { case none, fades, all }
    static let time = 0.2
    /// Quick things show no sign that they are under way.
    static let patience = 0.15
    /// Only the checks choose one.
    static var chosen: Amount?
    static var amount: Amount { chosen ?? (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .fades : .all) }
}

extension CALayer {
    /// Shows this property off by `from`, and lets it come back to what it is. There is one of these per property: the next one
    /// takes its place, so it should start from what `presentation()` shows.
    func glide(_ property: String, from: NSValue, to: NSValue) {
        let glide = CABasicAnimation(keyPath: property)
        (glide.isAdditive, glide.fromValue, glide.toValue) = (true, from, to)
        (glide.duration, glide.timingFunction) = (Motion.time, CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1))
        add(glide, forKey: property)
    }
    /// From this opacity to the one it has. Until `start`, a time as in CACurrentMediaTime, nothing changes.
    func fade(from: Float, start: Double? = nil) {
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.duration) = (from, 0.15)
        if let start { (fade.beginTime, fade.fillMode) = (convertTime(start, from: nil), .backwards) }
        add(fade, forKey: "opacity")
    }
}
