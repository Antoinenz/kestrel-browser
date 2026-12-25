import AppKit

extension NSView {
    /// Frames are written for left to right, and mirrored for languages that run the other way.
    func lay(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        view.frame = NSRect(x: isMirrored ? bounds.width - x - width : x, y: y, width: max(0, width), height: height)
    }
    var isMirrored: Bool { userInterfaceLayoutDirection == .rightToLeft }
}

/// Tabs, then toolbar, then page. The find bar and the suggestions lie over the page.
final class RootView: NSView {
    private let strip: NSView, bar: NSView, content: NSView, find: NSView, list: NSView
    init(strip: NSView, bar: NSView, content: NSView, find: NSView, list: NSView) {
        (self.strip, self.bar, self.content, self.find, self.list) = (strip, bar, content, find, list)
        super.init(frame: .zero)
        wantsLayer = true
        for view in [content, find, bar, strip, list] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.window.cgColor }
    /// Clicks on an empty place, in the toolbar or an empty tab, end up here.
    var makeMenu: (() -> NSMenu)?
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

    override func layout() {
        super.layout()
        let (row, gap, width) = (Look.row, Look.gap, bounds.width - Look.gap * 2)
        lay(strip, gap, gap, width, row)
        lay(bar, gap, gap + row + gap, width, row)
        lay(content, gap, Look.header, width, bounds.height - Look.header - gap)
        lay(find, bounds.width - gap - 14 - FindBar.size.width, Look.header + 10, FindBar.size.width, FindBar.size.height)
        // Centre the window buttons on the tab row.
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window?.standardWindowButton(kind), let bar = button.superview else { continue }
            button.setFrameOrigin(NSPoint(x: button.frame.minX, y: bar.bounds.height - gap - row / 2 - button.frame.height / 2))
        }
    }
}
