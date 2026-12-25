import AppKit

/// The horizontal strip. Laid out by hand and never animated, so a new tab is there on the next frame.
@MainActor final class TabStrip: NSView {
    unowned let browser: BrowserWindow
    private var items: [TabItem] = []
    private var lines: [CALayer] = []
    private let plus = IconButton("plus", "New Tab")
    private let leading: CGFloat = 80 // room for the window buttons
    /// Set after closing a tab with the mouse: widths stay put until the pointer leaves, so the next
    /// close button lands under it.
    private var frozenWidth: CGFloat?

    init(browser: BrowserWindow) {
        self.browser = browser
        super.init(frame: .zero)
        wantsLayer = true
        plus.target = browser
        plus.action = #selector(BrowserWindow.newTab(_:))
        addSubview(plus)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }

    func reload() {
        while items.count < browser.tabs.count { let i = TabItem(strip: self); items.append(i); addSubview(i) }
        while items.count > browser.tabs.count { items.removeLast().removeFromSuperview() }
        for (item, tab) in zip(items, browser.tabs) { item.show(tab, selected: tab === browser.selected) }
        needsLayout = true
    }

    /// A thin line between two plain tabs. None next to a filled one.
    func drawLines() {
        while lines.count < items.count { let l = CALayer(); lines.append(l); layer?.addSublayer(l) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (i, line) in lines.enumerated() {
                line.isHidden = i >= items.count || items[i].isFilled || (i + 1 < items.count && items[i + 1].isFilled)
                line.backgroundColor = Look.hairline.cgColor
                if !line.isHidden { line.frame = CGRect(x: items[i].frame.maxX + 1, y: 6, width: 1, height: 16) }
            }
        }
        CATransaction.commit()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); drawLines() }

    override func layout() {
        super.layout()
        guard !items.isEmpty else { return }
        let room = bounds.width - leading - Look.row - Look.gap * 2
        let width = min(frozenWidth ?? 220, 220, room / CGFloat(items.count)).rounded(.down)
        for (i, item) in items.enumerated() {
            item.frame = NSRect(x: leading + CGFloat(i) * width, y: 0, width: width - Look.gap, height: Look.row)
        }
        plus.frame = NSRect(x: leading + CGFloat(items.count) * width, y: 0, width: Look.row, height: Look.row)
        drawLines()
    }

    func close(_ item: TabItem) {
        guard let tab = item.tab else { return }
        frozenWidth = item.frame.width + Look.gap
        browser.close(tab)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseExited(with event: NSEvent) { frozenWidth = nil; needsLayout = true }
}

@MainActor final class TabItem: NSView {
    private unowned let strip: TabStrip
    private(set) weak var tab: Tab?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let fade = CAGradientLayer()
    private let closeButton = IconButton("xmark", "Close Tab", size: 9)
    private var selected = false
    private var hovered = false
    private var dwell: Timer?
    var isFilled: Bool { selected || hovered }

    init(strip: TabStrip) {
        self.strip = strip
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.corner
        label.lineBreakMode = .byClipping
        label.font = .systemFont(ofSize: 12)
        label.wantsLayer = true
        // Long titles fade out instead of ending in dots.
        fade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        (fade.startPoint, fade.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
        label.layer?.mask = fade
        closeButton.target = self
        closeButton.action = #selector(closeTab)
        for view in [icon, label, closeButton] { addSubview(view) }
        setAccessibilityRole(.radioButton)
        let menu = NSMenu()
        menu.addItem(withTitle: "Sleep Tab", action: #selector(sleepTab), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Sleep Other Tabs", action: #selector(sleepOthers), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close Tab", action: #selector(closeTab), keyEquivalent: "").target = self
        self.menu = menu
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ tab: Tab, selected: Bool) {
        if self.tab !== tab { dwell?.invalidate() }
        self.tab = tab
        self.selected = selected
        if label.stringValue != tab.title { label.stringValue = tab.title }
        icon.image = tab.icon ?? Look.symbol(tab.url == nil ? "plus.square" : "globe", "")
        icon.alphaValue = tab.isAsleep ? 0.45 : 1
        label.alphaValue = tab.isAsleep ? 0.55 : 1
        toolTip = tab.title
        setAccessibilityLabel(tab.isAsleep ? "\(tab.title), asleep" : tab.title)
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = (selected ? Look.fill : hovered ? Look.hover : .clear).cgColor
        label.textColor = .labelColor
        closeButton.isHidden = !isFilled || bounds.width < 60
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 7, y: 6, width: 16, height: 16)
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 28, y: ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - 28 - 26), height: h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = label.bounds
        fade.locations = [0, NSNumber(value: max(0, 1 - 18 / max(1, label.bounds.width))), 1]
        CATransaction.commit()
        closeButton.frame = NSRect(x: bounds.width - 23, y: 5, width: 18, height: 18)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
        strip.drawLines()
        // Resting on a sleeping tab wakes it, so it is often ready before the click.
        dwell = .scheduledTimer(withTimeInterval: 0.1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if let self, let tab = self.tab { self.strip.browser.prepare(tab) } }
        }
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
        strip.drawLines()
        dwell?.invalidate()
    }
    override func mouseDown(with event: NSEvent) { if let tab { strip.browser.select(tab) } }
    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { closeTab() } }
    @objc private func closeTab() { strip.close(self) }
    @objc private func sleepTab() { if let tab { strip.browser.sleep([tab]) } }
    @objc private func sleepOthers() { strip.browser.sleep(strip.browser.tabs.filter { $0 !== tab }) }
}

/// A borderless symbol that gets a rounded background under the pointer.
@MainActor final class IconButton: NSButton {
    private var hovered = false { didSet { needsDisplay = true } }
    init(_ symbol: String, _ name: String, size: CGFloat = 13) {
        super.init(frame: .zero)
        image = Look.symbol(symbol, name, size: size)
        toolTip = name
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = size < 12 ? 5 : Look.corner
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        if hovered, isEnabled {
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: layer?.cornerRadius ?? 0, yRadius: layer?.cornerRadius ?? 0).fill()
        }
        super.draw(dirtyRect)
    }
}
