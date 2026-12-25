import AppKit

/// The horizontal strip. Laid out by hand and never animated, so a new tab is there on the next frame.
final class TabStrip: NSView {
    private unowned let browser: BrowserWindow
    private var items: [TabItem] = []
    private var lines: [CALayer] = []
    private let plus = IconButton("plus", String(localized: "New Tab"))
    /// Where each tab starts and how wide it is, from the leading edge.
    private var slots: [(x: CGFloat, width: CGFloat)] = []
    private static let widest: CGFloat = 220, pinned: CGFloat = 36
    /// Set after closing a tab with the mouse: widths stay put until the pointer leaves, so the next
    /// close button lands under it.
    private var frozenWidth: CGFloat?
    /// The window buttons are not there in full screen.
    var isFullScreen = false { didSet { needsLayout = true } }
    private var leading: CGFloat { isFullScreen ? 0 : 80 }

    init(browser: BrowserWindow) {
        self.browser = browser
        super.init(frame: .zero)
        wantsLayer = true
        plus.target = browser
        plus.action = #selector(BrowserWindow.newTab)
        addSubview(plus)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(String(localized: "Tabs"))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }

    func reload() {
        while items.count < browser.tabs.count { let i = TabItem(strip: self); items.append(i); addSubview(i) }
        while items.count > browser.tabs.count { items.removeLast().removeFromSuperview() }
        for (item, tab) in zip(items, browser.tabs) {
            item.show(tab, icon: browser.profile.icons.icon(for: tab.url), selected: tab === browser.selected)
        }
        needsLayout = true
    }

    /// A thin line between two plain tabs. None next to a filled one.
    func drawLines() {
        while lines.count < items.count { let l = CALayer(); lines.append(l); layer?.addSublayer(l) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (i, line) in lines.enumerated() {
                line.isHidden = i >= items.count || drag != nil || items[i].isFilled || (i + 1 < items.count && items[i + 1].isFilled)
                line.backgroundColor = Look.hairline.cgColor
                if !line.isHidden { line.frame = CGRect(x: isMirrored ? items[i].frame.minX - 2 : items[i].frame.maxX + 1, y: 6, width: 1, height: 16) }
            }
        }
        CATransaction.commit()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); drawLines() }

    override func layout() {
        super.layout()
        let pins = browser.tabs.filter(\.isPinned).count
        let room = bounds.width - leading - Look.row - Look.gap * 2 - CGFloat(pins) * Self.pinned
        let width = min(frozenWidth ?? Self.widest, Self.widest, room / CGFloat(max(1, items.count - pins))).rounded(.down)
        var x = leading
        slots = browser.tabs.map { tab in
            defer { x += tab.isPinned ? Self.pinned : width }
            return (x, tab.isPinned ? Self.pinned : width)
        }
        for (item, slot) in zip(items, slots) {
            let at = drag.flatMap { $0.tab === item.tab ? min(max($0.x, leading), x - slot.width) : nil } ?? slot.x
            lay(item, at, 0, slot.width - Look.gap, Look.row)
        }
        lay(plus, x, 0, Look.row, Look.row)
        drawLines()
    }

    // MARK: Mouse

    func close(_ item: TabItem) {
        guard let tab = item.tab else { return }
        if !tab.isPinned { frozenWidth = item.frame.width + Look.gap }
        browser.close(tab)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseExited(with event: NSEvent) { frozenWidth = nil; needsLayout = true }

    /// The tab that follows the pointer, and where it is.
    private var drag: (tab: Tab, x: CGFloat)?
    private var held: (tab: Tab, start: CGFloat, grip: CGFloat)?

    private func position(_ event: NSEvent) -> CGFloat {
        let x = convert(event.locationInWindow, from: nil).x
        return isMirrored ? bounds.width - x : x
    }
    func press(_ tab: Tab, _ event: NSEvent) {
        browser.select(tab)
        guard let i = browser.tabs.firstIndex(of: tab), slots.indices.contains(i) else { return }
        let x = position(event)
        held = (tab, x, x - slots[i].x)
    }
    func pull(_ event: NSEvent) {
        guard let held, let i = browser.tabs.firstIndex(of: held.tab), slots.indices.contains(i) else { return }
        let x = position(event)
        guard drag != nil || abs(x - held.start) > 4 else { return }
        drag = (held.tab, x - held.grip)
        let middle = x - held.grip + slots[i].width / 2
        let to = slots.firstIndex { middle < $0.x + $0.width } ?? slots.count - 1
        if to != i, browser.tabs[to].isPinned == held.tab.isPinned { browser.move(held.tab, to: to) }
        needsLayout = true
    }
    func release() {
        (held, drag) = (nil, nil)
        needsLayout = true
    }

    func rested(on tab: Tab) { browser.prepare(tab) }

    func menu(for tab: Tab) -> NSMenu {
        let menu = NSMenu(), browser = browser
        menu.addItem(.action(tab.isPinned ? String(localized: "Unpin Tab") : String(localized: "Pin Tab")) { browser.pin(tab, !tab.isPinned) })
        menu.addItem(.separator())
        menu.addItem(.action(String(localized: "Sleep Tab")) { Task { await browser.sleep([tab]) } })
        menu.addItem(.action(String(localized: "Sleep Other Tabs")) { Task { await browser.sleep(browser.tabs.filter { $0 !== tab }) } })
        menu.addItem(.separator())
        menu.addItem(.action(String(localized: "Close Tab")) { browser.close(tab) })
        menu.addItem(.action(String(localized: "Close Other Tabs")) { for other in browser.tabs where other !== tab && !other.isPinned { browser.close(other) } })
        return menu
    }
}

final class TabItem: NSView {
    private unowned let strip: TabStrip
    private(set) weak var tab: Tab?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let fade = CAGradientLayer()
    private let closeButton = IconButton("xmark", String(localized: "Close Tab"), size: 9)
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
        label.layer?.mask = fade
        closeButton.target = self
        closeButton.action = #selector(closeTab)
        for view in [icon, label, closeButton] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ tab: Tab, icon image: NSImage?, selected: Bool) {
        if self.tab !== tab { dwell?.invalidate() }
        self.tab = tab
        self.selected = selected
        let title = tab.title
        if label.stringValue != title { label.stringValue = title }
        icon.image = image ?? Look.symbol(tab.url == nil ? "plus.square" : "globe", "")
        icon.alphaValue = tab.isAsleep ? 0.45 : 1
        label.alphaValue = tab.isAsleep ? 0.55 : 1
        toolTip = title
        setAccessibilityLabel(tab.isAsleep ? String(localized: "\(title), asleep") : title)
        setAccessibilityValue(selected ? 1 : 0)
        needsDisplay = true
    }
    override func accessibilityPerformPress() -> Bool {
        guard let tab else { return false }
        tab.owner?.select(tab)
        return true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = (selected ? Look.fill : hovered ? Look.hover : .clear).cgColor
        label.textColor = .labelColor
        label.isHidden = tab?.isPinned ?? false
        closeButton.isHidden = !isFilled || bounds.width < 60
    }

    override func layout() {
        super.layout()
        lay(icon, tab?.isPinned == true ? (bounds.width - 16) / 2 : 7, 6, 16, 16)
        let h = label.intrinsicContentSize.height
        lay(label, 28, ((bounds.height - h) / 2).rounded(), bounds.width - 28 - 26, h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = label.bounds
        fade.locations = [0, NSNumber(value: max(0, 1 - 18 / max(1, label.bounds.width))), 1]
        (fade.startPoint, fade.endPoint) = (CGPoint(x: isMirrored ? 1 : 0, y: 0.5), CGPoint(x: isMirrored ? 0 : 1, y: 0.5))
        CATransaction.commit()
        lay(closeButton, bounds.width - 23, 5, 18, 18)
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
            MainActor.assumeIsolated { if let self, let tab = self.tab { self.strip.rested(on: tab) } }
        }
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
        strip.drawLines()
        dwell?.invalidate()
    }
    override func mouseDown(with event: NSEvent) { if let tab { strip.press(tab, event) } }
    override func mouseDragged(with event: NSEvent) { strip.pull(event) }
    override func mouseUp(with event: NSEvent) { strip.release() }
    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { closeTab() } }
    override func menu(for event: NSEvent) -> NSMenu? { tab.map(strip.menu(for:)) }
    @objc private func closeTab() { strip.close(self) }
}
