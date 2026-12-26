import AppKit

/// The tabs, in a row at the top or in a list at the side. Laid out by hand and never animated, so a new tab is there on
/// the next frame.
final class TabStrip: NSView {
    private unowned let browser: BrowserWindow
    private var items: [TabItem] = []
    private var lines: [CALayer] = []
    private let plus = PlusButton()
    /// At the side, the tabs that are not pinned. They scroll when there are many.
    private let list = ListView()
    /// Where each tab is, as if everything ran from left to right.
    private var slots: [NSRect] = []
    private static let widest: CGFloat = 220, pinned: CGFloat = 36, tall: CGFloat = 30, step: CGFloat = 32
    /// At the side, this narrow shows only the icons.
    static let narrow: CGFloat = 36
    /// Set after closing a tab with the mouse: widths stay put until the pointer leaves, so the next
    /// close button lands under it.
    private var frozenWidth: CGFloat?
    var isAtSide = false { didSet { if isAtSide != oldValue { (offset, shouldReveal) = (0, true); reload() } } }
    /// The window buttons are not there in full screen.
    var isFullScreen = false { didSet { needsLayout = true } }
    private var leading: CGFloat { isFullScreen ? 0 : 80 }
    /// How far the list is scrolled.
    private var offset: CGFloat = 0
    private var shouldReveal = false
    private weak var shown: Tab?

    init(browser: BrowserWindow) {
        self.browser = browser
        super.init(frame: .zero)
        wantsLayer = true
        plus.target = browser
        plus.action = #selector(BrowserWindow.newTab)
        addSubview(list)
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
        if shown !== browser.selected { (shown, shouldReveal) = (browser.selected, true) }
        needsLayout = true
    }

    /// A thin line between two plain tabs. None next to a filled one, and none at the side.
    func drawLines() {
        while lines.count < items.count { let l = CALayer(); lines.append(l); layer?.addSublayer(l) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (i, line) in lines.enumerated() {
                line.isHidden = isAtSide || i >= items.count || drag != nil || items[i].isFilled || (i + 1 < items.count && items[i + 1].isFilled)
                line.backgroundColor = Look.hairline.cgColor
                if !line.isHidden { line.frame = CGRect(x: isMirrored ? items[i].frame.minX - 2 : items[i].frame.maxX + 1, y: 6, width: 1, height: 16) }
            }
        }
        CATransaction.commit()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); drawLines() }

    override func layout() {
        super.layout()
        list.isHidden = !isAtSide
        plus.isRow = isAtSide
        if isAtSide { layList() } else { layRow() }
        drawLines()
    }

    private func layRow() {
        let pins = browser.tabs.filter(\.isPinned).count
        let room = bounds.width - leading - Look.row - Look.gap * 2 - CGFloat(pins) * Self.pinned
        let width = min(frozenWidth ?? Self.widest, Self.widest, room / CGFloat(max(1, items.count - pins))).rounded(.down)
        var x = leading
        slots = browser.tabs.map { tab in
            defer { x += tab.isPinned ? Self.pinned : width }
            return NSRect(x: x, y: 0, width: (tab.isPinned ? Self.pinned : width) - Look.gap, height: Look.row)
        }
        for (item, slot) in zip(items, slots) {
            let at = drag.flatMap { $0.tab === item.tab ? min(max($0.at.x, leading), x - Look.gap - slot.width) : nil } ?? slot.minX
            put(item, in: self, NSRect(x: at, y: 0, width: slot.width, height: slot.height))
            item.isOnlyIcon = item.tab?.isPinned == true
        }
        if plus.superview !== self { addSubview(plus) }
        lay(plus, x, 0, Look.row, Look.row)
    }

    /// Pinned tabs are tiles in rows of as many as fit. The others follow below, one per line.
    private func layList() {
        let pins = browser.tabs.filter(\.isPinned).count, others = items.count - pins
        let columns = max(1, Int((bounds.width + Look.gap) / (Self.pinned + Look.gap)))
        let tile = ((bounds.width + Look.gap) / CGFloat(columns) - Look.gap).rounded(.down), line = Look.row + Look.gap
        let top = pins == 0 ? 0 : CGFloat((pins + columns - 1) / columns) * line + Look.gap
        lay(list, 0, top, bounds.width, max(0, bounds.height - top))
        // With the row for a new tab.
        let most = max(0, CGFloat(others + 1) * Self.step - list.bounds.height)
        if shouldReveal, list.bounds.height > 0, let i = browser.tabs.firstIndex(where: { $0 === browser.selected }), i >= pins {
            let y = CGFloat(i - pins) * Self.step
            // The last one shows what comes after it, too.
            let below = y + (i == items.count - 1 ? 2 : 1) * Self.step
            offset = min(max(offset, below - list.bounds.height), y)
        }
        if list.bounds.height > 0 { shouldReveal = false }
        offset = min(max(offset, 0), most)
        slots = browser.tabs.indices.map { i in
            i < pins ? NSRect(x: CGFloat(i % columns) * (tile + Look.gap), y: CGFloat(i / columns) * line, width: tile, height: Look.row)
                : NSRect(x: 0, y: top + CGFloat(i - pins) * Self.step - offset, width: bounds.width, height: Self.tall)
        }
        for (item, slot) in zip(items, slots) {
            var slot = slot
            let isPinned = item.tab?.isPinned == true
            if let drag, drag.tab === item.tab {
                if isPinned { slot.origin.x = min(max(drag.at.x, 0), bounds.width - slot.width) }
                slot.origin.y = min(max(drag.at.y, isPinned ? 0 : top - offset), isPinned ? top - line : top - offset + CGFloat(others - 1) * Self.step)
            }
            if !isPinned { slot.origin.y -= top }
            put(item, in: isPinned ? self : list, slot)
            item.isOnlyIcon = isPinned || bounds.width < 60
        }
        if plus.superview !== list { list.addSubview(plus) }
        list.lay(plus, 0, CGFloat(others) * Self.step - offset, bounds.width, Self.tall)
    }
    private func put(_ item: TabItem, in home: NSView, _ slot: NSRect) {
        if item.superview !== home { home.addSubview(item) }
        // The one that is dragged lies over the others.
        item.layer?.zPosition = drag?.tab === item.tab ? 1 : 0
        home.lay(item, slot.minX, slot.minY, slot.width, slot.height)
    }

    // MARK: Mouse

    override func scrollWheel(with event: NSEvent) {
        guard isAtSide else { return super.scrollWheel(with: event) }
        offset -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10)
        needsLayout = true
    }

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
    private var drag: (tab: Tab, at: NSPoint)?
    private var held: (tab: Tab, start: NSPoint, grip: NSPoint)?

    private func position(_ event: NSEvent) -> NSPoint {
        let at = convert(event.locationInWindow, from: nil)
        return NSPoint(x: isMirrored ? bounds.width - at.x : at.x, y: at.y)
    }
    func press(_ tab: Tab, _ event: NSEvent) {
        browser.select(tab)
        guard let i = browser.tabs.firstIndex(of: tab), slots.indices.contains(i) else { return }
        let at = position(event)
        held = (tab, at, NSPoint(x: at.x - slots[i].minX, y: at.y - slots[i].minY))
    }
    func pull(_ event: NSEvent) { pull(to: position(event)) }
    func pull(to at: NSPoint) {
        guard let held, let i = browser.tabs.firstIndex(of: held.tab), slots.indices.contains(i) else { return }
        guard drag != nil || hypot(at.x - held.start.x, at.y - held.start.y) > 4 else { return }
        drag = (held.tab, NSPoint(x: at.x - held.grip.x, y: at.y - held.grip.y))
        // The list follows when the pointer leaves it.
        if isAtSide, !held.tab.isPinned { offset += at.y > bounds.height ? 8 : at.y < list.frame.minY ? -8 : 0 }
        let middle = NSPoint(x: at.x - held.grip.x + slots[i].width / 2, y: isAtSide ? at.y - held.grip.y + slots[i].height / 2 : slots[i].midY)
        // To the nearest place among its own kind.
        let to = slots.indices.filter { browser.tabs[$0].isPinned == held.tab.isPinned }.min { a, b in
            hypot(slots[a].midX - middle.x, slots[a].midY - middle.y) < hypot(slots[b].midX - middle.x, slots[b].midY - middle.y)
        }
        if let to, to != i { browser.move(held.tab, to: to) }
        needsLayout = true
    }
    func release() {
        (held, drag) = (nil, nil)
        needsLayout = true
    }

    func rested(on tab: Tab) { browser.prepare(tab) }
}

/// Shows only what is inside it.
private final class ListView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}

/// A plus after the last tab. At the side it is a row like the tabs, with its name.
private final class PlusButton: IconButton {
    private let sign = NSImageView(), label = NSTextField(labelWithString: String(localized: "New Tab"))
    var isRow = false {
        didSet {
            guard isRow != oldValue else { return }
            show(isRow ? nil : Look.symbol("plus", ""), label.stringValue)
            for view in [sign, label] { view.isHidden = !isRow }
        }
    }
    init() {
        super.init("plus", label.stringValue)
        sign.image = Look.symbol("plus", "")
        label.font = .systemFont(ofSize: 12)
        (sign.contentTintColor, label.textColor) = (.secondaryLabelColor, .secondaryLabelColor)
        for view in [sign, label] {
            view.isHidden = true
            view.setAccessibilityElement(false)
            addSubview(view)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func layout() {
        super.layout()
        guard isRow else { return }
        let isNarrow = bounds.width < 60, h = label.intrinsicContentSize.height
        lay(sign, isNarrow ? (bounds.width - 16) / 2 : 7, (bounds.height - 16) / 2, 16, 16)
        label.isHidden = isNarrow
        lay(label, 28, ((bounds.height - h) / 2).rounded(), bounds.width - 34, h)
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
    /// Pinned, or in a list that is too narrow for more.
    var isOnlyIcon = false { didSet { if isOnlyIcon != oldValue { needsDisplay = true; needsLayout = true } } }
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
        label.isHidden = isOnlyIcon
        closeButton.isHidden = !isFilled || isOnlyIcon || bounds.width < 60
        // Without a line around it, a pinned tab at the side would look like a row that lost its name.
        layer?.borderWidth = tab?.isPinned == true && strip.isAtSide && !selected ? 1 : 0
        layer?.borderColor = Look.hairline.cgColor
    }

    override func layout() {
        super.layout()
        lay(icon, isOnlyIcon ? (bounds.width - 16) / 2 : 7, (bounds.height - 16) / 2, 16, 16)
        let h = label.intrinsicContentSize.height
        lay(label, 28, ((bounds.height - h) / 2).rounded(), bounds.width - 28 - 26, h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = label.bounds
        fade.locations = [0, NSNumber(value: max(0, 1 - 18 / max(1, label.bounds.width))), 1]
        (fade.startPoint, fade.endPoint) = (CGPoint(x: isMirrored ? 1 : 0, y: 0.5), CGPoint(x: isMirrored ? 0 : 1, y: 0.5))
        CATransaction.commit()
        lay(closeButton, bounds.width - 23, (bounds.height - 18) / 2, 18, 18)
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
    override func menu(for event: NSEvent) -> NSMenu? { tab.flatMap { $0.owner?.menu(for: $0) } }
    @objc private func closeTab() { strip.close(self) }
}
