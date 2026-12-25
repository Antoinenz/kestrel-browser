import AppKit

struct Row {
    enum Kind { case go, search, history }
    let kind: Kind
    let text: String
    let detail: String
    let url: String
}

/// Shows only the site's name until it is clicked, then the whole address.
@MainActor final class AddressField: NSTextField {
    var address = "" { didSet { if currentEditor() == nil { stringValue = short } } }
    private var short: String {
        guard let host = URL(string: address)?.host() else { return address }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    override func becomeFirstResponder() -> Bool {
        stringValue = address
        let done = super.becomeFirstResponder()
        currentEditor()?.selectAll(nil)
        return done
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        stringValue = short
    }
}

/// The address field and its list. Local results are ready within the keystroke; DuckDuckGo's are added when they arrive.
@MainActor final class Omnibox: NSObject, NSTextFieldDelegate {
    let field = AddressField()
    let list = SuggestionList()
    var onGo: ((URL) -> Void)?
    var suggestsFromWeb = true
    /// Time each keystroke spent getting its local results, in microseconds.
    var keystrokeCosts: [Double] = []
    private var rows: [Row] = []
    private var choice = 0
    private var typed = ""
    private var request: Task<Void, Never>?

    override init() {
        super.init()
        field.placeholderString = "Search DuckDuckGo or type an address"
        field.font = .systemFont(ofSize: 13)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        list.isHidden = true
        list.onPick = { [weak self] in self?.go($0) }
    }

    func controlTextDidChange(_ notification: Notification) {
        typed = field.stringValue
        let t = CACurrentMediaTime()
        rows = localRows(typed)
        keystrokeCosts.append((CACurrentMediaTime() - t) * 1e6)
        choice = 0
        show()
        request?.cancel()
        guard suggestsFromWeb, !rows.isEmpty, rows[0].kind == .search else { return }
        let text = typed
        request = Task {
            guard let url = URL(string: core.searchSuggestionsUrl(text: text)),
                  let (data, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled, typed == text else { return }
            let known = Set(rows.map(\.text))
            rows += core.parseSearchSuggestions(reply: data).filter { !known.contains($0) }.prefix(6).compactMap { s in
                core.resolve(text: s).map { Row(kind: .search, text: s, detail: "", url: $0.url) }
            }
            show()
        }
    }

    private func localRows(_ text: String) -> [Row] {
        guard let first = core.resolve(text: text) else { return [] }
        let head = Row(kind: first.isSearch ? .search : .go, text: text, detail: first.isSearch ? "Search DuckDuckGo" : "Open", url: first.url)
        return [head] + core.suggest(text: text, limit: 4).map { Row(kind: .history, text: $0.title.isEmpty ? $0.url : $0.title, detail: $0.url, url: $0.url) }
    }

    private func show() { list.show(rows, choice: choice) }

    func dismiss() {
        request?.cancel()
        rows = []
        show()
    }

    private func go(_ row: Row) {
        dismiss()
        if let url = URL(string: row.url) { onGo?(url) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            // The row for typed text is made here, not read from the list, so a fast Return never uses an old one.
            if let row = choice > 0 && choice < rows.count ? rows[choice] : localRows(field.stringValue).first { go(row) }
        case #selector(NSResponder.moveDown(_:)) where !rows.isEmpty: move(1)
        case #selector(NSResponder.moveUp(_:)) where !rows.isEmpty: move(-1)
        case #selector(NSResponder.cancelOperation(_:)) where !rows.isEmpty: dismiss()
        default: return false
        }
        return true
    }

    private func move(_ step: Int) {
        choice = (choice + step + rows.count) % rows.count
        field.stringValue = choice == 0 ? typed : rows[choice].kind == .history ? rows[choice].url : rows[choice].text
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        show()
    }

    func controlTextDidEndEditing(_ notification: Notification) { dismiss() }
}

/// Drawn inside the browser window, over the page, so opening it does not create a window.
@MainActor final class SuggestionList: NSView {
    var onPick: ((Row) -> Void)?
    private var views: [NSTextField] = []
    private var rows: [Row] = []
    private var choice = 0
    static let rowHeight: CGFloat = 32

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        shadow = NSShadow()
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 10
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        for (i, view) in views.enumerated() {
            view.superview?.layer?.backgroundColor = i == choice ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).cgColor : nil
        }
    }

    func show(_ rows: [Row], choice: Int) {
        self.rows = rows
        self.choice = choice
        isHidden = rows.isEmpty
        while views.count < rows.count {
            let holder = NSView()
            holder.wantsLayer = true
            holder.layer?.cornerRadius = 6
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            holder.addSubview(label)
            addSubview(holder)
            views.append(label)
        }
        for (i, view) in views.enumerated() {
            view.superview?.isHidden = i >= rows.count
            guard i < rows.count else { continue }
            let text = NSMutableAttributedString(string: rows[i].text, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
            if !rows[i].detail.isEmpty {
                text.append(NSAttributedString(string: "  —  " + rows[i].detail, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
            }
            view.attributedStringValue = text
        }
        setFrameSize(NSSize(width: frame.width, height: CGFloat(rows.count) * Self.rowHeight + 12))
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        for (i, view) in views.enumerated() {
            view.superview?.frame = NSRect(x: 6, y: 6 + CGFloat(i) * Self.rowHeight, width: bounds.width - 12, height: Self.rowHeight)
            let h = view.intrinsicContentSize.height
            view.frame = NSRect(x: 10, y: ((Self.rowHeight - h) / 2).rounded(), width: bounds.width - 32, height: h)
        }
    }

    // Acts on mouse down, because a click takes focus from the field and that hides the list.
    override func mouseDown(with event: NSEvent) {
        let i = Int((convert(event.locationInWindow, from: nil).y - 6) / Self.rowHeight)
        if rows.indices.contains(i) { onPick?(rows[i]) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
}
