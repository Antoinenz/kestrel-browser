import AppKit

extension NSView {
    /// Frames are written for left to right, and mirrored for languages that run the other way.
    func lay(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        view.frame = NSRect(x: isMirrored ? bounds.width - x - width : x, y: y, width: max(0, width), height: height)
    }
    var isMirrored: Bool { userInterfaceLayoutDirection == .rightToLeft }
}

/// Tabs, then toolbar, then page. With the tabs at the side the toolbar comes first. The find bar, the suggestions and what
/// is said about a tab lie over the page.
final class RootView: NSView {
    private let edge = SideEdge()
    /// How wide the tabs are at the side, or nothing when they are at the top.
    var side: CGFloat? { didSet { needsLayout = true } }
    /// The window buttons are not there in full screen.
    var isFullScreen = false { didSet { needsLayout = true } }
    private let strip: NSView, bar: NSView, content: NSView, find: NSView, list: NSView
    init(strip: NSView, bar: NSView, content: NSView, find: NSView, list: NSView, card: NSView) {
        (self.strip, self.bar, self.content, self.find, self.list) = (strip, bar, content, find, list)
        super.init(frame: .zero)
        wantsLayer = true
        for view in [content, find, strip, edge, list, bar, card] { addSubview(view) }
        edge.onDrag = { [weak self] x in
            guard let self else { return }
            let width = (isMirrored ? bounds.width - x : x) - Look.gap
            // In between there would be room for no more than two letters.
            side = width < 90 ? TabStrip.narrow : min(max(width, 130), 400)
        }
        edge.onEnd = { [weak self] in if let side = self?.side { Settings.sideWidth = side } }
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
        edge.isHidden = side == nil
        let top: CGFloat
        if let side {
            top = gap + row + gap
            // Always some room for the page.
            let side = min(side, max(TabStrip.narrow, width - 320)), height = bounds.height - top - gap, buttons: CGFloat = isFullScreen ? 0 : 80
            lay(bar, gap + buttons, gap, width - buttons, row)
            lay(strip, gap, top, side, height)
            lay(content, gap + side + gap, top, width - side - gap, height)
            lay(edge, gap + side - 1, top, gap + 2, height)
        } else {
            top = Look.header
            lay(strip, gap, gap, width, row)
            lay(bar, gap, gap + row + gap, width, row)
            lay(content, gap, top, width, bounds.height - top - gap)
        }
        lay(find, bounds.width - gap - 14 - FindBar.size.width, top + 10, FindBar.size.width, FindBar.size.height)
        // Centre the window buttons on the tab row.
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window?.standardWindowButton(kind), let bar = button.superview else { continue }
            button.setFrameOrigin(NSPoint(x: button.frame.minX, y: bar.bounds.height - gap - row / 2 - button.frame.height / 2))
        }
    }
}

/// Between the tabs at the side and the page, to change how wide they are.
private final class SideEdge: NSView {
    /// Where the pointer is in the window's content.
    var onDrag: (CGFloat) -> Void = { _ in }
    var onEnd: () -> Void = {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) { if let superview { onDrag(superview.convert(event.locationInWindow, from: nil).x) } }
    override func mouseUp(with event: NSEvent) { onEnd() }
}
