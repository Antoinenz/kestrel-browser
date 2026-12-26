import AppKit

/// One line in the list below the address field.
struct Row: Equatable {
    /// An address, a site that completes what is typed, words to search for, an open tab, a known page, a bang.
    enum Kind { case go, site, search, tab, page, bang }
    let kind: Kind
    let text: String
    var detail = ""
    var url = ""
    var isBookmark = false
    var tab: UInt64?
    /// Pages say on a second line where they are.
    var isTall: Bool { [.site, .tab, .page].contains(kind) }
}

/// Drawn inside the browser window, over the page, so opening it does not create a window.
final class SuggestionList: NSView {
    var onPick: ((Row) -> Void)?
    /// The icon of a site.
    var icon: (URL?) -> NSImage? = { _ in nil }
    private var views: [RowView] = []
    private var titles: [NSTextField] = []
    private(set) var rows: [Row] = []
    /// Where each row begins, and the title above it if there is one.
    private var places: [(y: CGFloat, title: String?)] = []
    private var choice = 0
    private var pointed: Int?
    private static let title: CGFloat = 26, low: CGFloat = 28, tall: CGFloat = 42, edge: CGFloat = 6

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        shadow = NSShadow()
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 12
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    /// Without those there is no room for in the window.
    func fitting(_ rows: [Row], typed: String) -> [Row] {
        guard let superview else { return rows }
        let room = superview.bounds.height - frame.minY - 12, places = place(rows, typed)
        return rows.indices.prefix { places[$0].y + Self.height(rows[$0]) + Self.edge <= room }.map { rows[$0] }
    }
    private static func height(_ row: Row) -> CGFloat { row.isTall ? tall : low }

    private func place(_ rows: [Row], _ typed: String) -> [(y: CGFloat, title: String?)] {
        var y = Self.edge
        return rows.indices.map { i in
            var title: String?
            // The first one is what Return opens and needs no title, and neither do more of its kind.
            if i > 0, rows[i].kind != rows[i - 1].kind {
                switch rows[i].kind {
                case .search: title = String(localized: "Search DuckDuckGo")
                case .tab: title = String(localized: "Switch to Tab")
                case .page: title = String(localized: "Bookmarks and History")
                default: break
                }
            }
            if title != nil { y += Self.title }
            defer { y += Self.height(rows[i]) }
            return (y, title)
        }
    }

    func show(_ rows: [Row], choice: Int, typed: String) {
        if rows != self.rows { pointed = nil }
        (self.rows, self.choice, places) = (rows, choice, place(rows, typed))
        isHidden = rows.isEmpty
        while views.count < rows.count { let view = RowView(); views.append(view); addSubview(view) }
        for (i, view) in views.enumerated() {
            view.isHidden = i >= rows.count
            if i < rows.count { view.show(rows[i], typed: typed, icon: picture(rows[i])) }
        }
        let needed = places.compactMap(\.title)
        while titles.count < needed.count {
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            titles.append(label)
            addSubview(label)
        }
        for (i, label) in titles.enumerated() {
            label.isHidden = i >= needed.count
            if i < needed.count { label.stringValue = needed[i] }
        }
        mark()
        let height = rows.indices.last.map { places[$0].y + Self.height(rows[$0]) + Self.edge } ?? 0
        setFrameSize(NSSize(width: frame.width, height: height))
        needsLayout = true
    }

    private func picture(_ row: Row) -> NSImage? {
        switch row.kind {
        case .search, .bang: Look.symbol("magnifyingglass", "", size: 12)
        case .go, .site, .tab, .page: icon(URL(string: row.url)) ?? Look.symbol("globe", "", size: 12)
        }
    }
    private func mark() { for (i, view) in views.enumerated() { (view.isChosen, view.isPointedAt) = (i == choice, i == pointed) } }

    override func layout() {
        super.layout()
        var titles = titles[...]
        for i in rows.indices {
            lay(views[i], Self.edge, places[i].y, bounds.width - Self.edge * 2, Self.height(rows[i]))
            guard places[i].title != nil, let label = titles.popFirst() else { continue }
            let h = label.intrinsicContentSize.height
            lay(label, Self.edge + 9, places[i].y - h - 4, bounds.width - 30, h)
        }
    }

    // MARK: Mouse

    private func row(_ event: NSEvent) -> Int? {
        let y = convert(event.locationInWindow, from: nil).y
        return rows.indices.first { places[$0].y <= y && y < places[$0].y + Self.height(rows[$0]) }
    }
    override func mouseMoved(with event: NSEvent) {
        let new = row(event)
        if new != pointed { pointed = new; mark() }
    }
    override func mouseExited(with event: NSEvent) { pointed = nil; mark() }
    // Acts on mouse down, because a click takes focus from the field and that hides the list.
    override func mouseDown(with event: NSEvent) { if let i = row(event) { onPick?(rows[i]) } }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
}

private final class RowView: NSView {
    private let icon = NSImageView(), title = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")
    private var row = Row(kind: .go, text: "")
    private var typed = ""
    var isChosen = false { didSet { if isChosen != oldValue { dress() } } }
    var isPointedAt = false { didSet { if isPointedAt != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        for label in [title, detail] { (label.lineBreakMode, label.usesSingleLineMode) = (.byTruncatingTail, true) }
        detail.font = .systemFont(ofSize: 11)
        for view in [icon, title, detail] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = isChosen ? NSColor.selectedContentBackgroundColor.cgColor : isPointedAt ? NSColor.labelColor.withAlphaComponent(0.07).cgColor : nil
    }

    func show(_ row: Row, typed: String, icon image: NSImage?) {
        if icon.image !== image { icon.image = image }
        guard row != self.row || typed != self.typed else { return }
        (self.row, self.typed) = (row, typed)
        detail.stringValue = row.detail
        setAccessibilityLabel(row.detail.isEmpty ? row.text : "\(row.text), \(row.detail)")
        dress()
        needsLayout = true
    }

    private func dress() {
        let strong: NSColor = isChosen ? .alternateSelectedControlTextColor : .labelColor
        let weak = isChosen ? strong.withAlphaComponent(0.75) : .secondaryLabelColor
        let text = NSMutableAttributedString(string: row.text, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: strong])
        // What a search adds to the typed words is less loud than the words.
        let start = (typed as NSString).length
        if row.kind == .search, start < text.length, row.text.lowercased().hasPrefix(typed.lowercased()) {
            text.addAttribute(.foregroundColor, value: weak, range: NSRange(location: start, length: text.length - start))
        }
        title.attributedStringValue = text
        detail.textColor = weak
        icon.contentTintColor = weak
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        lay(icon, 9, (bounds.height - 16) / 2, 16, 16)
        let first = title.intrinsicContentSize, second = detail.intrinsicContentSize, width = bounds.width - 34 - 10
        if row.isTall, !row.detail.isEmpty {
            let top = ((bounds.height - first.height - second.height - 1) / 2).rounded()
            lay(title, 34, top, width, first.height)
            lay(detail, 34, top + first.height + 1, width, second.height)
        } else {
            // Labels keep a little room at both ends, which their own size leaves out.
            let taken = row.detail.isEmpty ? width : min(first.width.rounded(.up) + 6, width)
            lay(title, 34, ((bounds.height - first.height) / 2).rounded(), taken, first.height)
            lay(detail, 34 + taken + 4, ((bounds.height - second.height) / 2 + 1).rounded(), width - taken - 4, second.height)
        }
    }
}
