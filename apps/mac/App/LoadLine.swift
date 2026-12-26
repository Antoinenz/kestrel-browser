import WebKit

/// A thin line along the top of the page that grows while the page loads.
final class LoadLine: NSView {
    private let bar = CALayer()
    private weak var page: WKWebView?
    private var watch: [NSKeyValueObservation] = []
    /// Since when it is there, or nothing when no page loads.
    private(set) var since: Double?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(bar)
        bar.opacity = 0
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { still { bar.backgroundColor = NSColor.controlAccentColor.cgColor } }

    /// Nothing for what is not a web page.
    func follow(_ page: WKWebView?) {
        guard page !== self.page || page == nil && since != nil else { return }
        self.page = page
        since = nil
        still { bar.opacity = 0 }
        bar.removeAllAnimations()
        watch = page.map { [$0.observe(\.estimatedProgress) { [weak self] _, _ in self?.changed() }, $0.observe(\.isLoading) { [weak self] _, _ in self?.changed() }] } ?? []
        if page != nil { move() }
    }
    private nonisolated func changed() { MainActor.assumeIsolated { move() } }

    private func move() {
        let loads = page?.isLoading == true, isNew = since == nil
        guard loads || !isNew else { return }
        let from = bar.presentation()?.bounds.width ?? bar.bounds.width, now = CACurrentMediaTime()
        if loads, isNew {
            since = now
            still { bar.opacity = 1 }
            bar.fade(from: 0, start: now + Motion.patience)
        }
        lay()
        if !isNew, Motion.amount == .all, abs(from - bar.bounds.width) > 0.5 {
            bar.glide("bounds.size.width", from: from - bar.bounds.width as NSNumber, to: 0 as NSNumber)
        }
        guard !loads else { return }
        since = nil
        let seen = bar.presentation()?.opacity ?? 0
        still { bar.opacity = 0 }
        // Reaches the end first. A quick page's line was never seen, and stays so.
        bar.fade(from: seen, start: now + Motion.time)
    }

    override func layout() {
        super.layout()
        lay()
    }
    private func lay() {
        still {
            bar.anchorPoint.x = isMirrored ? 1 : 0
            bar.frame = bounds
            bar.bounds.size.width = bounds.width * (page?.isLoading == true ? page?.estimatedProgress ?? 0 : 1)
        }
    }
    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
