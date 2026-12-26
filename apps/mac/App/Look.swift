import AppKit

/// Sizes and colours, measured from Helium's pictures (docs/13-helium-features.md).
enum Look {
    static let row: CGFloat = 28
    static let gap: CGFloat = 3
    static let corner: CGFloat = 8
    /// Classic: tabs, then toolbar.
    static let header = gap + row + gap + row + gap

    static let window = color(0xffffff, 0x1d1f1c)
    /// Of a new tab, a little apart from the window around it.
    static let page = color(0xf7f7f7, 0x252724)
    static let fill = color(0xe8e8e8, 0x3b3d3a)
    static let hover = color(0xf3f3f3, 0x2b2d2a)
    static let hairline = color(0xe4e4e4, 0x2f3034)

    private static func color(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { look in
            let v = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
    }
    /// Made once each, because every tab asks for one each time the tabs are drawn.
    static func symbol(_ name: String, _ label: String, size: CGFloat = 13) -> NSImage {
        let key = "\(name) \(size) \(label)"
        if let image = symbols[key] { return image }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: label)!.withSymbolConfiguration(.init(pointSize: size, weight: .medium))!
        symbols[key] = image
        return image
    }
    private static var symbols: [String: NSImage] = [:]
}
