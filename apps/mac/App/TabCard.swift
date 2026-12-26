import AppKit

/// What a tab is and what it costs, shown while the pointer rests on it. Lies over the page like the list of suggestions, so it
/// needs no window. Nothing is made or measured until then.
final class TabCard: NSView {
    let title = NSTextField(wrappingLabelWithString: ""), address = NSTextField(wrappingLabelWithString: ""), facts = NSTextField(labelWithString: "")
    /// The tab it is about, from when the pointer comes to it.
    private(set) weak var tab: Tab?
    private weak var item: NSView?
    private var isBeside = false
    /// Before it shows, while it does, and before it goes.
    private var timer: Timer?
    private var isLeaving = false
    /// When the tab's process had used how much of the processor.
    private var last: (at: Double, used: Double, process: pid_t)?
    static let size: CGFloat = 280, patience = 0.45
    private static let edge: CGFloat = 10

    init() {
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        layer?.cornerRadius = Look.corner
        layer?.borderWidth = 1
        shadow = NSShadow()
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 12
        title.font = .systemFont(ofSize: 13, weight: .medium)
        for label in [title, address] {
            label.maximumNumberOfLines = 2
            label.cell?.truncatesLastVisibleLine = true
            label.isSelectable = false
        }
        // Addresses have no spaces to break at.
        address.lineBreakMode = .byCharWrapping
        facts.lineBreakMode = .byTruncatingTail
        for label in [address, facts] { (label.font, label.textColor) = (.systemFont(ofSize: 11), .secondaryLabelColor) }
        for label in [title, address, facts] { addSubview(label) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Look.fill.cgColor
        // At the top it lies over the address field, which has the same colour.
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
    }
    /// Never in the way of a click.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The pointer moved to this tab, or to none of them.
    func point(at tab: Tab?, _ item: NSView?, isBeside: Bool) {
        guard let tab, let item else {
            if isHidden { return hide() }
            // Between two tabs there is a gap.
            guard !isLeaving else { return }
            isLeaving = true
            timer?.invalidate()
            timer = .scheduledTimer(withTimeInterval: 0.1, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.hide() } }
            return
        }
        timer?.invalidate()
        (self.tab, self.item, self.isBeside, last, isLeaving) = (tab, item, isBeside, nil, false)
        _ = load(tab)
        // From one tab to the next there is no more waiting.
        if isHidden { timer = .scheduledTimer(withTimeInterval: Self.patience, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.appear() } } } else { appear() }
    }
    func hide() {
        timer?.invalidate()
        (timer, tab, last, isLeaving) = (nil, nil, nil, false)
        isHidden = true
    }

    private func appear() {
        let isNew = isHidden
        isHidden = false
        update()
        if isNew, !isHidden, Motion.amount != .none { layer?.fade(from: 0) }
        timer = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        timer?.tolerance = 0.2
    }

    private func update() {
        guard let tab, let item, let superview, item.window != nil else { return hide() }
        (title.stringValue, address.stringValue) = (tab.title, tab.url.map { Omnibox.short($0.absoluteString) } ?? "")
        facts.stringValue = describe(tab)
        // Below the tab, or beside it when the tabs are at the side.
        let at = superview.convert(item.bounds, from: item), room = superview.bounds, width = min(Self.size, room.width - Look.gap * 2)
        var y = Self.edge - 1
        for label in [title, address, facts] {
            label.isHidden = label.stringValue.isEmpty
            guard !label.isHidden else { continue }
            let height = label.sizeThatFits(NSSize(width: width - Self.edge * 2 + 4, height: 200)).height.rounded(.up)
            // Labels keep a little room at both ends.
            label.frame = NSRect(x: Self.edge - 2, y: y, width: width - Self.edge * 2 + 4, height: height)
            y += height + 3
        }
        y += Self.edge - 4
        let x = isBeside ? isMirrored ? at.minX - 6 - width : at.maxX + 6 : isMirrored ? at.maxX - width : at.minX
        let top = isBeside ? at.minY : at.maxY + 4
        frame = NSRect(x: min(max(x, Look.gap), room.maxX - width - Look.gap).rounded(), y: max(Look.gap, min(top, room.maxY - y - Look.gap)).rounded(), width: width, height: y)
    }

    /// One line, only with what there is to say.
    private func describe(_ tab: Tab) -> String {
        if tab.isAsleep { return String(localized: "Asleep") }
        guard tab.webView != nil else { return "" }
        var facts: [String] = []
        if tab.saved != nil { facts.append(String(localized: "Waking up")) } else if tab.isLoading { facts.append(String(localized: "Loading…")) }
        switch tab.sound {
        case .none: break
        case .playing: facts.append(String(localized: "Playing sound"))
        case .muted: facts.append(String(localized: "Muted"))
        }
        let megabytes = tab.megabytes
        if megabytes > 0 {
            let memory = (Int64(megabytes) * 1_048_576).formatted(.byteCount(style: .memory))
            facts.append(tab.sharesProcess ? String(localized: "\(memory) with others of this site") : memory)
        }
        if let load = load(tab) { facts.append(String(localized: "\(load.formatted(.percent.precision(.fractionLength(0)))) CPU")) }
        return facts.joined(separator: " · ")
    }
    /// How much of one processor core the page kept busy since the last time, or nothing the first time.
    private func load(_ tab: Tab) -> Double? {
        let now = (at: CACurrentMediaTime(), used: tab.processorTime, process: tab.process)
        defer { last = now }
        guard let last, now.process > 0, last.process == now.process, now.at - last.at > 0.2 else { return nil }
        return max(0, (now.used - last.used) / (now.at - last.at))
    }
}
