import AppKit

/// Holds pages. The top one is seen; a page put at the bottom is hidden by it but still counts as visible,
/// so WebKit paints it. That is how a page wakes, or is photographed, without the user seeing it.
final class PageArea: NSView {
    private let cover = NSView()
    private var shown: Picture?
    var onTouch: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.corner
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        cover.wantsLayer = true
        cover.layer?.contentsGravity = .topLeft
        cover.layer?.isOpaque = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Look.window.cgColor
        layer?.borderColor = Look.hairline.cgColor
    }

    private func place(_ view: NSView, _ where_: NSWindow.OrderingMode) {
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: where_, relativeTo: nil)
    }

    /// Everything happens in one go, so no frame in between can be empty.
    func show(_ page: NSView?, cover picture: Picture?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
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
