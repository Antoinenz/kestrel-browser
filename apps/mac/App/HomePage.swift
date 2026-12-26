import AppKit
import BrowserCore

/// What an empty tab shows: the sites that are visited the most, the first bookmarks, and the tabs closed last. There is one
/// per window for all its empty tabs. It comes up as it was, and what has changed since is looked for in the background, so
/// that a new tab never waits for it.
final class HomePage: NSView {
    private weak var browser: BrowserWindow?
    private let scroll = NSScrollView(), sheet = Sheet()
    private let sites = Section(String(localized: "Frequently Visited")), marks = Section(String(localized: "Bookmarks"))
    private let closed = Section(String(localized: "Recently Closed"))
    private var sections: [Section] { [sites, marks, closed] }
    private var found = Found()
    /// The version of the history that this was found in. Nothing if it has to be looked for again.
    private var seen: UInt64?
    private var looking: Task<Void, Never>?
    /// Only for a profile that has nothing to show yet.
    private lazy var welcome: NSView = addCentered([
        NSTextField.text(String(localized: "The sites you visit often will be here.")),
        NSButton(title: Command.importData.title, target: NSApp.delegate, action: Command.importData.action),
    ])

    nonisolated private struct Found { var sites: [Site] = [], marks: [KeptPage] = [] }
    nonisolated private static let most = 8

    init(browser: BrowserWindow) {
        self.browser = browser
        super.init(frame: .zero)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = sheet
        addSubview(scroll)
        for section in sections { sheet.addSubview(section.title) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.page.cgColor }

    // MARK: What it shows

    /// Looks for changes if it can be seen. Returns at once.
    func refresh() {
        guard superview != nil else { return }
        looking?.cancel()
        looking = Task { [weak self] in
            guard !Task.isCancelled, let self, let core = browser?.profile.core else { return }
            if Settings.showsSites, let (version, new) = await Self.look(in: core, since: seen) {
                guard !Task.isCancelled else { return }
                (seen, found) = (version, new)
            }
            fill()
        }
    }
    func bookmarksChanged() {
        looking?.cancel()
        seen = nil
        refresh()
    }

    /// Nothing if the history is still the same.
    @concurrent private static func look(in core: Core, since seen: UInt64?) async -> (UInt64, Found)? {
        // At the start it is still being read.
        if seen == nil { core.waitForHistory() }
        let version = core.historyVersion()
        guard version != seen else { return nil }
        // Those in folders were put away.
        let marks = core.bookmarks().filter(\.folder.isEmpty)
        return (version, Found(sites: core.topSites(limit: UInt32(most)), marks: Array(marks.prefix(most))))
    }

    /// The buttons stay and only get other names.
    private func fill() {
        guard let browser, superview != nil else { return }
        let isOn = Settings.showsSites, icons = browser.profile.icons
        fill(sites, isOn ? found.sites : []) { button, site in
            guard let url = URL(string: site.url) else { return }
            button.show(site.host, letter: site.host, icon: icons.icon(for: url), help: site.url) { [weak self] in self?.go(url, inNewTab: $0) }
            button.remove = (String(localized: "Remove"), { [weak self] in
                self?.browser?.profile.core.hideSite(host: site.host)
                self?.refresh()
            })
        }
        fill(marks, isOn ? found.marks : []) { button, mark in
            guard let url = URL(string: mark.url) else { return }
            let host = url.host() ?? mark.url
            button.show(mark.title.isEmpty ? host : mark.title, letter: host, icon: icons.icon(for: url), help: mark.url) { [weak self] in self?.go(url, inNewTab: $0) }
            button.remove = (String(localized: "Remove Bookmark"), { [weak self] in
                self?.browser?.profile.marks.forgetBookmark(url: mark.url, folder: mark.folder)
                self?.browser?.session.bookmarksChanged()
            })
        }
        fill(closed, isOn ? Array(browser.closedTabs.prefix(5)) : []) { button, tab in
            button.isRow = true
            button.show(tab.title, letter: "", icon: icons.icon(for: tab.url), help: tab.url?.absoluteString ?? "") { [weak browser, weak tab] _ in
                if let tab { browser?.reopen(tab) }
            }
        }
        let isNew = isOn && seen != nil && sections.allSatisfy { $0.count == 0 }
        if isNew || welcome.superview != nil { welcome.isHidden = !isNew }
        // The Tab key goes from the address field through all of them and back.
        let field = browser.omnibox.field
        field.nextKeyView = sections.flatMap { $0.buttons.prefix($0.count) }.reversed().reduce(field as NSView) { next, button in
            button.nextKeyView = next
            return button
        }
        needsLayout = true
    }
    private func go(_ url: URL, inNewTab: Bool) {
        if inNewTab { browser?.open(URLRequest(url: url), from: browser?.selected, select: false) } else { browser?.go(to: url) }
    }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { browser?.omnibox.field.nextKeyView = nil }
    }
    private func fill<Item>(_ section: Section, _ items: [Item], _ show: (HomeButton, Item) -> Void) {
        while section.buttons.count < items.count {
            let button = HomeButton()
            section.buttons.append(button)
            sheet.addSubview(button)
        }
        for (button, item) in zip(section.buttons, items) { show(button, item) }
        for (i, button) in section.buttons.enumerated() { button.isHidden = i >= items.count }
        section.title.isHidden = items.isEmpty
        section.count = items.count
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        scroll.frame = bounds
        // All in one row, or in two of half as many. Anything in between looks torn.
        let room = scroll.contentSize, columns = room.width >= 660 ? Self.most : Self.most / 2
        let width = min(room.width - 32, CGFloat(columns) * (columns == Self.most ? 88 : 104)), step = (width / CGFloat(columns)).rounded(.down)
        let edge = ((step - HomeButton.face) / 2).rounded(), tall = HomeButton.tall
        // How high all of it is, and where each part begins.
        var height: CGFloat = 0
        let places = sections.map { section -> CGFloat in
            guard section.count > 0 else { return height }
            if height > 0 { height += 30 }
            defer { height += 24 + (section === closed ? CGFloat(section.count) * Look.row : CGFloat((section.count + columns - 1) / columns) * (tall + 14) - 14) }
            return height
        }
        sheet.frame = NSRect(x: 0, y: 0, width: room.width, height: max(room.height, height + 48))
        scroll.verticalScrollElasticity = sheet.frame.height > room.height ? .allowed : .none
        // A little above the middle, where it looks centred.
        let x = ((room.width - width) / 2).rounded(), top = max(24, ((room.height - height) * 0.4).rounded())
        for (section, place) in zip(sections, places) {
            section.title.alignment = isMirrored ? .right : .left
            sheet.lay(section.title, x + edge - 2, top + place, width - edge * 2, 16)
            for (i, button) in section.buttons.prefix(section.count).enumerated() {
                if section === closed {
                    sheet.lay(button, x + edge - 8, top + place + 24 + CGFloat(i) * Look.row, width - edge * 2 + 16, Look.row)
                } else {
                    sheet.lay(button, x + CGFloat(i % columns) * step, top + place + 24 + CGFloat(i / columns) * (tall + 14), step, tall)
                }
            }
        }
    }
}

private final class Sheet: NSView {
    override var isFlipped: Bool { true }
}

private final class Section {
    let title: NSTextField
    var buttons: [HomeButton] = []
    /// How many of them are used.
    var count = 0
    init(_ name: String) {
        title = NSTextField(labelWithString: name)
        title.font = .systemFont(ofSize: 11, weight: .medium)
        title.textColor = .secondaryLabelColor
        title.isHidden = true
    }
}

/// A site as a tile with its name below, or a closed tab as a row.
final class HomeButton: NSButton {
    static let face: CGFloat = 48, tall: CGFloat = 70
    var isRow = false
    /// What the last item of its menu says and does.
    var remove: (title: String, run: () -> Void)?
    private var name = "", letter = "", icon: NSImage?
    /// Told whether to open it in a new tab.
    private var open: (Bool) -> Void = { _ in }
    private var isHovered = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        (title, isBordered, target, action) = ("", false, self, #selector(press))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ name: String, letter: String, icon: NSImage?, help: String, open: @escaping (Bool) -> Void) {
        self.open = open
        guard name != self.name || icon !== self.icon || help != toolTip else { return }
        (self.name, self.letter, self.icon, toolTip) = (name, letter.first { $0.isLetter || $0.isNumber }.map { $0.uppercased() } ?? "", icon, help)
        // VoiceOver reads that of the cell, which has no title.
        setAccessibilityLabel(name)
        cell?.setAccessibilityLabel(name)
        needsDisplay = true
    }

    // MARK: Using it

    @objc private func press() { open(NSApp.currentEvent?.modifierFlags.contains(.command) == true) }
    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber != 2 { super.otherMouseDown(with: event) } }
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { open(true) }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let remove else { return super.menu(for: event) }
        return NSMenu([.action(String(localized: "Open")) { [weak self] in self?.open(false) }, .action(String(localized: "Open in New Tab")) { [weak self] in self?.open(true) },
                       .separator(), .action(remove.title, remove.run)])
    }
    /// With the Tab key, whatever macOS is set to. A click leaves the address field ready for typing.
    override var acceptsFirstResponder: Bool { NSApp.currentEvent?.type != .leftMouseDown }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor && window != nil }
    override func keyDown(with event: NSEvent) { if event.charactersIgnoringModifiers == "\r" { open(event.modifierFlags.contains(.command)) } else { super.keyDown(with: event) } }
    override func becomeFirstResponder() -> Bool {
        scrollToVisible(bounds)
        return super.becomeFirstResponder()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    // MARK: Drawing

    /// Drawn by hand, it would not get the colour that suits light or dark by itself.
    private static let globe = Look.symbol("globe", "").withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))!
    private var box: NSRect { isRow ? bounds : NSRect(x: ((bounds.width - Self.face) / 2).rounded(), y: 0, width: Self.face, height: Self.face) }
    private var shape: NSBezierPath { NSBezierPath(roundedRect: box, xRadius: isRow ? Look.corner : 12, yRadius: isRow ? Look.corner : 12) }
    override var focusRingMaskBounds: NSRect { box }
    override func drawFocusRingMask() { shape.fill() }

    override func draw(_ dirtyRect: NSRect) {
        if !isRow { Look.fill.setFill(); shape.fill() }
        if isHovered || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.12 : 0.06).setFill()
            shape.fill()
        }
        let box = box
        if isRow {
            (icon ?? Self.globe).draw(in: NSRect(x: isMirrored ? bounds.width - 24 : 8, y: (bounds.height - 16) / 2, width: 16, height: 16), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            write(name, 12, .labelColor, isMirrored ? .right : .left, NSRect(x: isMirrored ? 8 : 32, y: 6, width: bounds.width - 40, height: 16))
            return
        }
        if let icon {
            let size: CGFloat = 20
            icon.draw(in: NSRect(x: box.midX - size / 2, y: box.midY - size / 2, width: size, height: size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        } else { write(letter, 20, .secondaryLabelColor, .center, NSRect(x: box.minX, y: box.midY - 12.5, width: box.width, height: 25)) }
        write(name, 11, .labelColor, .center, NSRect(x: 4, y: Self.face + 7, width: bounds.width - 8, height: 15))
    }
    private func write(_ text: String, _ size: CGFloat, _ color: NSColor, _ alignment: NSTextAlignment, _ place: NSRect) {
        let style = NSMutableParagraphStyle()
        (style.alignment, style.lineBreakMode) = (alignment, .byTruncatingTail)
        let font = NSFont.systemFont(ofSize: size, weight: size > 16 ? .medium : .regular)
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]).draw(with: place, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
