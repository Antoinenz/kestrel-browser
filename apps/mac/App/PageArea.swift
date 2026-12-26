import WebKit

/// Holds pages. The top one is seen; a page put at the bottom is hidden by it but still counts as visible,
/// so WebKit paints it. That is how a page wakes, or is photographed, without the user seeing it.
final class PageArea: NSView {
    private let cover = NSView()
    private var shown: Picture?
    private let link = LinkLabel()
    let line = LoadLine()
    var onTouch: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        // That of the window less the gap, before macOS 27 can say it.
        layer?.cornerRadius = if #available(macOS 26, *) { 13 } else { Look.corner }
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        cover.wantsLayer = true
        cover.layer?.contentsGravity = .topLeft
        cover.layer?.isOpaque = true
        // Over the pages, but under a picture, which looks as if the page were there.
        addSubview(line)
        line.layer?.zPosition = 1
        cover.layer?.zPosition = 2
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Look.window.cgColor
        layer?.borderColor = Look.hairline.cgColor
    }

    /// The curve of the window's corners goes on inside. All four are alike, because a layer has only one radius that
    /// costs nothing.
    @available(macOS 27, *) override var cornerConfiguration: NSViewCornerConfiguration? { .corners(radius: .containerConcentric(Look.corner)) }
    @available(macOS 27, *) override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        guard let all = effectiveCornerRadii else { return }
        layer?.cornerRadius = max(all.topLeft, all.topRight, all.bottomLeft, all.bottomRight)
    }

    private func place(_ view: NSView, _ where_: NSWindow.OrderingMode) {
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: where_, relativeTo: nil)
    }

    /// Where the link under the pointer leads.
    func showLink(_ url: URL?) {
        link.stringValue = url?.absoluteString ?? ""
        guard url != nil else { return link.removeFromSuperview() }
        addSubview(link, positioned: .above, relativeTo: nil)
        needsLayout = true
    }
    override func layout() {
        super.layout()
        lay(line, 0, 0, bounds.width, 3)
        let size = link.intrinsicContentSize
        lay(link, 6, bounds.height - size.height - 6, min(size.width, bounds.width * 0.6), size.height)
    }

    /// Everything happens in one go, so no frame in between can be empty.
    func show(_ page: NSView?, cover picture: Picture?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        link.removeFromSuperview()
        line.follow(page as? WKWebView)
        if let page { place(page, .above) }
        if let picture {
            cover.layer?.contentsScale = window?.backingScaleFactor ?? 2
            if shown !== picture { cover.layer?.contents = picture.contents }
            shown = picture
            place(cover, .above)
        } else { uncover() }
        CATransaction.commit()
    }
    func uncover() {
        shown = nil
        cover.removeFromSuperview()
        cover.layer?.contents = nil
    }
    func hideBehind(_ page: NSView) { if page.superview !== self { place(page, .below) } }

    // The picture swallows clicks, because the page below may not have the same thing in that place yet.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === cover ? self : hit
    }
    override func mouseDown(with event: NSEvent) { onTouch?() }
    override func scrollWheel(with event: NSEvent) { onTouch?() }
}

/// Never in the way of the pointer.
private final class LinkLabel: NSTextField {
    init() {
        super.init(frame: .zero)
        (isEditable, isSelectable, isBordered, drawsBackground) = (false, false, false, false)
        font = .systemFont(ofSize: 11)
        textColor = .labelColor
        lineBreakMode = .byTruncatingMiddle
        wantsLayer = true
        layer?.cornerRadius = 5
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { let s = super.intrinsicContentSize; return NSSize(width: s.width + 12, height: s.height + 6) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        Look.fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        cell?.drawInterior(withFrame: bounds.insetBy(dx: 4, dy: 3), in: self)
    }
}
