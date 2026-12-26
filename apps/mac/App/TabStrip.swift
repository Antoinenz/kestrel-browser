import AppKit

/// The tabs, in a row at the top or in a list at the side. Laid out by hand. Every tab is at its place at once, and when a few
/// of them come, go or move, only the picture of it slides (Motion.swift).
final class TabStrip: NSView {
    private unowned let browser: BrowserWindow
    private var items: [TabItem] = []
    /// Of closed tabs, until they have shrunk away.
    private var leaving: [TabItem] = []
    /// How many tabs came or went since the last layout, or nothing if all of them stayed where they were.
    private var changes: Int?
    private var laid: (size: NSSize, isAtSide: Bool)?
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
    /// Of a tab that is not pinned, with the gap after it.
    private var width = widest
    var isAtSide = false { didSet { if isAtSide != oldValue { (offset, shouldReveal) = (0, true); reload() } } }
    /// The window buttons are not there in full screen.
    var isFullScreen = false { didSet { needsLayout = true } }
    private var leading: CGFloat { isFullScreen ? 0 : 80 }
    /// How far the list is scrolled.
    private var offset: CGFloat = 0
    private var shouldReveal = false
    private weak var shown: Tab?
    /// What it says about the tab under the pointer. The window puts it over the page.
    let card = TabCard()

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
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
    /// Tabs have their own. The button for a new tab does not, so it leads here, too.
    override func menu(for event: NSEvent) -> NSMenu? { browser.stripMenu() }

    func reload() {
        let tabs = browser.tabs
        if items.count != tabs.count || !zip(items, tabs).allSatisfy({ $0.id == $1.id && $0.isPinned == $1.isPinned }) {
            var old = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            items = tabs.map { old.removeValue(forKey: $0.id) ?? TabItem(strip: self, tab: $0) }
            let new = items.filter { $0.superview == nil }
            new.forEach(addSubview)
            old.values.forEach { $0.isLeaving = true }
            leaving += old.values
            changes = (changes ?? 0) + new.count + old.count
        }
        for (item, tab) in zip(items, tabs) {
            item.show(tab, icon: browser.profile.icons.icon(for: tab.url), selected: tab === browser.selected)
        }
        if shown !== browser.selected { (shown, shouldReveal) = (browser.selected, true); card.hide() }
        needsLayout = true
        // A window that is not there may not be laid out for a long time.
        if window?.isVisible != true { sweep(to: 0) }
    }
    private func sweep(to most: Int) { while leaving.count > most { leaving.removeFirst().removeFromSuperview() } }

    /// A thin line between two plain tabs. None next to a filled one, and none at the side.
    private func drawLines() {
        for (i, item) in items.enumerated() {
            item.hasLine = !isAtSide && drag == nil && !item.isFilled && !(i + 1 < items.count && items[i + 1].isFilled)
        }
    }

    override func layout() {
        super.layout()
        let isSame = laid.map { $0 == (bounds.size, isAtSide) } ?? false, scrolled = offset
        // More at a time would be a blur, and a window that changes its size moves everything by itself.
        var moves = isSame && window?.isVisible == true && Motion.amount != .none && changes.map { $0 <= 3 } ?? false
        let before = moves ? items.map { (place(of: $0), seen($0)) } : [], sign = moves ? seen(plus) : .zero
        if !isSame { items.forEach { $0.stop() }; plus.layer?.removeAllAnimations(); card.hide() }
        if changes != nil || !isSame, !moves { sweep(to: 0) }
        (laid, changes) = ((bounds.size, isAtSide), nil)

        list.isHidden = !isAtSide
        plus.isRow = isAtSide
        if isAtSide { layList() } else { layRow() }

        // A long way to scroll is a jump, too.
        if abs(offset - scrolled) > Self.step * 3 { moves = false; sweep(to: 0) }
        if moves {
            let isWhole = Motion.amount == .all
            for (item, old) in zip(items, before) {
                if item.isNew {
                    item.layer?.fade(from: 0)
                    if isWhole { item.glide(from: edge(of: item)) }
                } else if isWhole, item.tab !== drag?.tab, place(of: item) != old.0, bounds.intersects(old.1) || bounds.intersects(place(of: item)) {
                    item.glide(from: convert(old.1, to: item.superview))
                }
            }
            if isWhole { plus.slide(from: convert(sign, to: plus.superview)) }
            // However fast tabs are closed, no more than three are on their way out.
            sweep(to: isWhole ? 3 : 0)
            for item in leaving where item.alphaValue > 0 {
                item.leave(to: edge(of: item)) { [weak self, weak item] in
                    item?.removeFromSuperview()
                    self?.leaving.removeAll { $0 === item }
                }
            }
        }
        for item in items {
            item.isNew = false
            item.isInView = item.superview === self || list.bounds.intersects(item.frame)
        }
        findPointer()
        if card.tab !== hovered?.tab { card.hide() }
        drawLines()
    }
    private func place(of view: NSView) -> NSRect { convert(view.frame, from: view.superview) }
    /// Where it is on screen now, which is not its place while it slides.
    private func seen(_ view: NSView) -> NSRect { convert(view.layer?.presentation()?.frame ?? view.frame, from: view.superview) }
    /// Where a tab grows from and shrinks to: the side it starts at, or behind the row above it.
    private func edge(of item: TabItem) -> NSRect {
        var edge = item.frame
        if isAtSide { edge.origin.y -= Self.step / 2; return edge }
        edge.size.width = min(edge.width, Look.row)
        if isMirrored { edge.origin.x = item.frame.maxX - edge.width }
        return edge
    }

    private func layRow() {
        let pins = browser.tabs.filter(\.isPinned).count
        let room = bounds.width - leading - Look.row - Look.gap * 2 - CGFloat(pins) * Self.pinned
        // Not rounded, or what is left over would change with every tab, and the button behind them would jump about.
        width = min(frozenWidth ?? Self.widest, Self.widest, room / CGFloat(max(1, items.count - pins)))
        var end = leading, x = leading
        slots = browser.tabs.map { tab in
            let start = x
            end += tab.isPinned ? Self.pinned : width
            x = end.rounded()
            return NSRect(x: start, y: 0, width: x - start - Look.gap, height: Look.row)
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
        // The one in use, which is also the one that is dragged, lies over the others.
        item.layer?.zPosition = item.tab === browser.selected ? 1 : 0
        home.lay(item, slot.minX, slot.minY, slot.width, slot.height)
    }

    // MARK: Mouse

    override func scrollWheel(with event: NSEvent) {
        guard isAtSide else { return super.scrollWheel(with: event) }
        card.hide()
        offset -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10)
        needsLayout = true
    }

    func close(_ item: TabItem) {
        guard let tab = item.tab else { return }
        if !tab.isPinned { frozenWidth = width }
        browser.close(tab)
    }

    /// The one tab under the pointer. Worked out here for all of them, because tabs also move below a pointer that stands
    /// still, and then none of them is told that it left.
    private weak var hovered: TabItem?
    /// Where the pointer is in the window, or nothing if the window is not the one in use. The checks bring their own.
    lazy var pointer: () -> NSPoint? = { [weak self] in
        guard let window = self?.window, window.isKeyWindow else { return nil }
        return window.mouseLocationOutsideOfEventStream
    }
    private weak var rested: TabItem?
    private var dwell: Timer?

    private func findPointer() {
        let at = pointer().map { convert($0, from: nil) }.flatMap { bounds.contains($0) ? $0 : nil }
        func isUnder(_ view: NSView) -> Bool {
            guard let home = view.superview, !view.isHidden, let at = at.map({ convert($0, to: home) }) else { return false }
            return view.frame.contains(at) && home.bounds.contains(at)
        }
        let now = items.first(where: isUnder)
        if now !== hovered {
            hovered?.isHovered = false
            now?.isHovered = true
            hovered = now
            dwell?.invalidate()
            rested = nil
            drawLines()
        }
        for item in items {
            item.closeButton.isPointed = item === now && isUnder(item.closeButton)
            if let speaker = item.speaker { speaker.isPointed = item === now && isUnder(speaker) }
        }
        plus.isPointed = now == nil && isUnder(plus)
    }
    override func mouseEntered(with event: NSEvent) { pointerMoved() }
    override func mouseMoved(with event: NSEvent) { pointerMoved() }
    func pointerMoved() {
        findPointer()
        guard hovered !== rested || hovered == nil && card.tab != nil else { return }
        rested = hovered
        card.point(at: hovered?.tab, hovered, isBeside: isAtSide)
        guard hovered != nil else { return }
        // Resting on a sleeping tab wakes it, so it is often ready before the click. A tab that only came to lie under the
        // pointer does not count.
        dwell = .scheduledTimer(withTimeInterval: 0.1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if let self, let tab = self.rested?.tab { self.browser.prepare(tab) } }
        }
    }
    override func mouseExited(with event: NSEvent) {
        findPointer()
        card.hide()
        guard frozenWidth != nil else { return }
        (frozenWidth, changes) = (nil, changes ?? 0)
        needsLayout = true
    }

    /// Grey while another window is in front, like everything in the title bar of a Mac app.
    var isDim = false { didSet { if isDim != oldValue { items.forEach { $0.dress() } } } }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // When the window closes, this view goes with it.
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowTurned), name: name, object: window)
        }
        windowTurned()
    }
    @objc private func windowTurned() {
        isDim = window?.isMainWindow != true
        findPointer()
        card.hide()
    }

    /// The tab that follows the pointer, and where it is.
    private var drag: (tab: Tab, at: NSPoint)?
    private var held: (tab: Tab, start: NSPoint, grip: NSPoint)?

    private func position(_ event: NSEvent) -> NSPoint {
        let at = convert(event.locationInWindow, from: nil)
        return NSPoint(x: isMirrored ? bounds.width - at.x : at.x, y: at.y)
    }
    func press(_ tab: Tab, _ event: NSEvent) {
        card.hide()
        Trail.add("tab pressed")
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
        if drag != nil { changes = changes ?? 0 }
        (held, drag) = (nil, nil)
        needsLayout = true
    }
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

/// The strip knows where the pointer is, for the same reason as with the tabs.
class StripButton: IconButton {
    var isPointed = false { didSet { if isPointed != oldValue { needsDisplay = true } } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
    }
    override func draw(_ dirtyRect: NSRect) {
        if isPointed {
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: layer?.cornerRadius ?? 0, yRadius: layer?.cornerRadius ?? 0).fill()
        }
        super.draw(dirtyRect)
    }
}

/// A plus after the last tab. At the side it is a row like the tabs, with its name.
private final class PlusButton: StripButton {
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
    func slide(from old: NSRect) {
        guard old.origin != frame.origin else { return }
        layer?.glide("position", from: NSValue(point: NSPoint(x: old.minX - frame.minX, y: old.minY - frame.minY)), to: NSValue(point: .zero))
    }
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

/// One tab in the strip, from when it opens until it is closed.
final class TabItem: NSView {
    private unowned let strip: TabStrip
    private(set) weak var tab: Tab?
    let id: UInt64
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let fade = CAGradientLayer()
    let closeButton = StripButton("xmark", String(localized: "Close Tab"), size: 9)
    /// There while it plays sound or is muted. A click turns the sound off or on, except where there is only room for an icon.
    private(set) var speaker: StripButton?
    /// After the tab, in the gap.
    private let line = CALayer()
    private(set) var isPinned = false
    private var selected = false
    var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    /// Not laid out yet.
    var isNew = true
    /// Its tab is closed. Only a picture now.
    var isLeaving = false { didSet { setAccessibilityElement(!isLeaving); hasLine = false } }
    /// Pinned, or in a list that is too narrow for more.
    var isOnlyIcon = false { didSet { if isOnlyIcon != oldValue { needsDisplay = true; needsLayout = true } } }
    var isFilled: Bool { selected || isHovered }
    var hasLine = false { didSet { if hasLine != oldValue { still { line.isHidden = !hasLine } } } }

    /// Turns in place of the icon while the page loads. Not there at any other time, nor while nobody can see it.
    private var ring: CAShapeLayer?
    private var loadsSince: Double?
    var isInView = false { didSet { if isInView != oldValue { showRing() } } }

    init(strip: TabStrip, tab: Tab) {
        (self.strip, self.tab, id) = (strip, tab, tab.id)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.corner
        // The line lies outside.
        clipsToBounds = false
        icon.wantsLayer = true
        label.lineBreakMode = .byClipping
        label.font = .systemFont(ofSize: 12)
        label.wantsLayer = true
        // Long titles fade out instead of ending in dots.
        fade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        label.layer?.mask = fade
        closeButton.target = self
        closeButton.action = #selector(closeTab)
        for view in [icon, label, closeButton] { addSubview(view) }
        line.isHidden = true
        layer?.addSublayer(line)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = isLeaving ? nil : super.hitTest(point)
        return isOnlyIcon && hit != nil && hit === speaker ? self : hit
    }

    /// What it shows, so that a change in one tab costs the others nothing.
    private struct Shown: Equatable { let title: String, icon: ObjectIdentifier, isSelected: Bool, isPinned: Bool, isAsleep: Bool, loads: Bool, sound: Tab.Sound }
    private var shown: Shown?
    private static let new = Look.symbol("plus.square", ""), globe = Look.symbol("globe", "")

    func show(_ tab: Tab, icon image: NSImage?, selected: Bool) {
        let title = tab.title, image = image ?? (tab.url == nil ? Self.new : Self.globe)
        let now = Shown(title: title, icon: ObjectIdentifier(image), isSelected: selected, isPinned: tab.isPinned, isAsleep: tab.isAsleep, loads: tab.showsLoading, sound: tab.sound)
        guard now != shown else { return }
        shown = now
        (self.selected, isPinned) = (selected, now.isPinned)
        if label.stringValue != title { label.stringValue = title }
        icon.image = image
        setAccessibilityLabel(now.isAsleep ? String(localized: "\(title), asleep") : now.sound == .playing ? String(localized: "\(title), playing sound") : now.sound == .muted ? String(localized: "\(title), muted") : title)
        showSpeaker(now.sound)
        setAccessibilityValue(selected ? 1 : 0)
        if now.loads != (loadsSince != nil) { loadsSince = now.loads ? CACurrentMediaTime() : nil }
        dress()
        showRing()
    }
    private func showSpeaker(_ sound: Tab.Sound) {
        guard sound != .none else {
            if speaker != nil { needsLayout = true }
            speaker?.removeFromSuperview()
            speaker = nil
            return
        }
        let button = speaker ?? {
            let new = StripButton("", "", size: 10)
            (new.target, new.action) = (self, #selector(turnSound))
            addSubview(new)
            speaker = new
            needsLayout = true
            return new
        }()
        if sound == .muted { button.show("speaker.slash.fill", String(localized: "Unmute Tab")) } else { button.show("speaker.wave.2.fill", String(localized: "Mute Tab")) }
    }
    @objc private func turnSound() { if let tab { tab.owner?.toggleSound(tab) } }
    func dress() {
        let isAsleep = shown?.isAsleep == true, strength = strip.isDim ? 0.45 : 1
        icon.alphaValue = loadsSince != nil ? 0 : isAsleep ? 0.45 * strength : strength
        label.alphaValue = isAsleep ? 0.55 * strength : strength
        speaker?.alphaValue = 0.9 * strength
        needsDisplay = true
    }

    /// Core Animation holds the ring back for a moment, so that a quick page leaves the icon alone.
    private func showRing() {
        guard (loadsSince != nil && isInView) != (ring != nil) else { return }
        let seen = icon.layer?.presentation()?.opacity ?? 1
        guard let loadsSince, isInView else {
            ring?.removeFromSuperlayer()
            ring = nil
            if loadsSince == nil, Motion.amount != .none { icon.layer?.fade(from: seen) }
            return
        }
        let ring = CAShapeLayer(), start = loadsSince + Motion.patience
        ring.path = CGPath(ellipseIn: CGRect(x: 2, y: 2, width: 12, height: 12), transform: nil)
        (ring.fillColor, ring.lineWidth, ring.lineCap, ring.strokeEnd) = (nil, 2, .round, 0.7)
        self.ring = ring
        layer?.addSublayer(ring)
        ring.fade(from: 0, start: start)
        icon.layer?.fade(from: seen, start: start)
        if Motion.amount == .all {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            (turn.byValue, turn.duration, turn.repeatCount) = (2 * Double.pi, 0.9, .infinity)
            // Many that load together turn together.
            turn.beginTime = ring.convertTime(start, from: nil)
            ring.add(turn, forKey: "turn")
        }
        needsDisplay = true
        needsLayout = true
    }

    /// Slides here from where it was. The text is not stretched: only the box and the end of the title follow the width, and
    /// what is at the end of the tab stays there.
    func glide(from old: NSRect, to new: NSRect? = nil) {
        let a = old, b = new ?? frame, end: CGFloat = isMirrored ? -1 : 1
        func move(_ to: NSRect) -> NSValue { NSValue(point: NSPoint(x: to.minX - frame.minX, y: to.minY - frame.minY)) }
        layer?.glide("position", from: move(a), to: move(b))
        guard abs(a.width - b.width) > 0.1 else { return }
        // Not as one rectangle, because Core Animation turns a negative width around.
        let (from, to, title) = (a.width - frame.width, b.width - frame.width, -label.frame.width)
        layer?.glide("bounds.size.width", from: from as NSNumber, to: to as NSNumber)
        // What is inside starts at the right then.
        if isMirrored { layer?.glide("bounds.origin.x", from: -from as NSNumber, to: -to as NSNumber) }
        for part in [closeButton.layer, isOnlyIcon ? nil : speaker?.layer, line] { part?.glide("position.x", from: end * from as NSNumber, to: end * to as NSNumber) }
        fade.glide("bounds.size.width", from: max(from, title) as NSNumber, to: max(to, title) as NSNumber)
    }
    func leave(to edge: NSRect, _ done: @escaping () -> Void) {
        let old = layer?.presentation()
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        layer?.zPosition = -1
        alphaValue = 0
        layer?.fade(from: old?.opacity ?? 1)
        glide(from: old?.frame ?? frame, to: edge)
        CATransaction.commit()
    }
    func stop() { for layer in [layer, closeButton.layer, speaker?.layer, line, fade] { layer?.removeAllAnimations() } }
    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let tab else { return false }
        tab.owner?.select(tab)
        return true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let fill = selected && !strip.isDim ? Look.fill.cgColor : isFilled ? Look.hover.cgColor : nil
        // It appears at once and goes softly.
        if let last = layer?.backgroundColor, fill == nil, Motion.amount != .none {
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            (fade.fromValue, fade.toValue, fade.duration) = (last, last.copy(alpha: 0), 0.15)
            layer?.add(fade, forKey: "backgroundColor")
        } else if fill != nil { layer?.removeAnimation(forKey: "backgroundColor") }
        layer?.backgroundColor = fill
        label.textColor = .labelColor
        label.isHidden = isOnlyIcon
        closeButton.isHidden = !isFilled || isOnlyIcon || bounds.width < 60
        // Without a line around it, a pinned tab at the side would look like a row that lost its name.
        layer?.borderWidth = tab?.isPinned == true && strip.isAtSide && !selected ? 1 : 0
        layer?.borderColor = Look.hairline.cgColor
        still {
            line.backgroundColor = Look.hairline.cgColor
            ring?.strokeColor = (strip.isDim ? NSColor.tertiaryLabelColor : .controlAccentColor).cgColor
        }
    }

    override func layout() {
        super.layout()
        lay(icon, isOnlyIcon ? (bounds.width - 16) / 2 : 7, (bounds.height - 16) / 2, 16, 16)
        let h = label.intrinsicContentSize.height
        lay(label, 28, ((bounds.height - h) / 2).rounded(), bounds.width - 28 - (speaker == nil ? 26 : 44), h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring?.frame = icon.frame
        line.frame = CGRect(x: isMirrored ? -2 : bounds.width + 1, y: 6, width: 1, height: 16)
        fade.anchorPoint = CGPoint(x: isMirrored ? 1 : 0, y: 0.5)
        fade.frame = label.bounds
        fade.locations = [0, NSNumber(value: max(0, 1 - 18 / max(1, label.bounds.width))), 1]
        (fade.startPoint, fade.endPoint) = (CGPoint(x: isMirrored ? 1 : 0, y: 0.5), CGPoint(x: isMirrored ? 0 : 1, y: 0.5))
        CATransaction.commit()
        lay(closeButton, bounds.width - 23, (bounds.height - 18) / 2, 18, 18)
        // It stays where it is when the close button comes, or a click would close the tab.
        if let speaker {
            if isOnlyIcon { lay(speaker, bounds.width - 14, bounds.height - 14, 14, 14) } else { lay(speaker, bounds.width - (bounds.width < 60 ? 20 : 42), (bounds.height - 18) / 2, 18, 18) }
        }
    }

    override func mouseDown(with event: NSEvent) { if let tab { strip.press(tab, event) } }
    override func mouseDragged(with event: NSEvent) { strip.pull(event) }
    override func mouseUp(with event: NSEvent) { strip.release() }
    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { closeTab() } }
    override func menu(for event: NSEvent) -> NSMenu? {
        strip.card.hide()
        return tab.flatMap { $0.owner?.menu(for: $0) }
    }
    @objc private func closeTab() { strip.close(self) }
}
