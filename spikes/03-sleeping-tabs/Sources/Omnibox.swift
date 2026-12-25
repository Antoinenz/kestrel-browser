import AppKit

struct Row {
    enum Kind { case go, search, history, bang }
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
    /// The site of a finished bang, shown in front of the words.
    let site = SiteLabel()
    var onGo: ((URL) -> Void)?
    var suggestsFromWeb = true
    /// Time each keystroke spent getting its local results, in microseconds.
    var keystrokeCosts: [Double] = []
    private var bang: String?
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
        let t = CACurrentMediaTime()
        takeFinishedBang()
        typed = field.stringValue
        rows = localRows(typed)
        keystrokeCosts.append((CACurrentMediaTime() - t) * 1e6)
        choice = 0
        show()
        request?.cancel()
        // Words meant for another site are not DuckDuckGo's business.
        guard suggestsFromWeb, !rows.isEmpty, rows[0].kind == .search, bang == nil, core.resolve(text: typed)?.site == nil,
              !rows.contains(where: { $0.kind == .bang }) else { return }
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
        guard let first = core.resolve(text: bang.map { "!\($0) \(text)" } ?? text) else { return [] }
        let head: Row
        if let site = first.site {
            head = Row(kind: first.isSearch ? .search : .go, text: first.isSearch ? first.words : site, detail: first.isSearch ? "Search \(site)" : "Open", url: first.url)
        } else {
            head = Row(kind: first.isSearch ? .search : .go, text: text, detail: first.isSearch ? "Search DuckDuckGo" : "Open", url: first.url)
        }
        if bang != nil { return [head] }
        // The first one can be the site that Return opens already.
        let bangs = core.matchingBangs(text: text, limit: 6).filter { first.site == nil || $0.site != first.site }
            .map { Row(kind: .bang, text: "!" + $0.trigger, detail: $0.site, url: "") }
        if !bangs.isEmpty || first.site != nil { return [head] + bangs.prefix(5) }
        return [head] + core.suggest(text: text, limit: 4).map { Row(kind: .history, text: $0.title.isEmpty ? $0.url : $0.title, detail: $0.url, url: $0.url) }
    }

    private func show() { list.show(rows, choice: choice) }

    func dismiss() {
        request?.cancel()
        setBang(nil)
        rows = []
        show()
    }

    // MARK: Bangs

    private var editor: NSTextView? { field.currentEditor() as? NSTextView }

    /// A known bang followed by a space leaves the text and becomes the site's name in front of it.
    private func takeFinishedBang() {
        guard bang == nil, let editor, !editor.hasMarkedText(), editor.selectedRange().length == 0 else { return }
        let text = editor.string as NSString
        let before = text.substring(to: editor.selectedRange().location)
        guard before.last?.isWhitespace == true, let word = before.split(whereSeparator: \.isWhitespace).last, word.hasPrefix("!") else { return }
        finish(String(word.dropFirst()))
    }

    /// Takes the bang being typed out of the text, whole or not, and puts this one in its place.
    private func finish(_ trigger: String) {
        guard let site = core.resolve(text: "!" + trigger)?.site, let editor else { return }
        let text = editor.string as NSString
        let before = text.substring(to: editor.selectedRange().location)
        guard let start = before.range(of: "!", options: .backwards)?.lowerBound else { return }
        let kept = String(before[..<start])
        field.stringValue = kept + String(text.substring(from: (before as NSString).length).drop(while: \.isWhitespace))
        editor.setSelectedRange(NSRange(location: (kept as NSString).length, length: 0))
        setBang(trigger, site: site)
    }

    private func setBang(_ trigger: String?, site name: String = "") {
        guard bang != trigger else { return }
        bang = trigger
        site.name = name
    }

    /// Delete at the start of the words turns the site's name back into the bang.
    private func undoBang() -> Bool {
        guard let bang, let editor, editor.selectedRange() == NSRange(location: 0, length: 0) else { return false }
        setBang(nil)
        field.stringValue = "!\(bang) \(field.stringValue)"
        editor.setSelectedRange(NSRange(location: (bang as NSString).length + 1, length: 0))
        refresh()
        return true
    }

    private func go(_ row: Row) {
        if row.kind == .bang { return complete(row) }
        dismiss()
        if let url = URL(string: row.url) { onGo?(url) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            // The row for typed text is made here, not read from the list, so a fast Return never uses an old one.
            if let row = choice > 0 && choice < rows.count ? rows[choice] : localRows(field.stringValue).first { go(row) }
        case #selector(NSResponder.insertTab(_:)) where rows.contains { $0.kind == .bang }:
            complete(rows[choice].kind == .bang ? rows[choice] : rows.first { $0.kind == .bang }!)
        case #selector(NSResponder.deleteBackward(_:)): return undoBang()
        case #selector(NSResponder.moveDown(_:)) where !rows.isEmpty: move(1)
        case #selector(NSResponder.moveUp(_:)) where !rows.isEmpty: move(-1)
        case #selector(NSResponder.cancelOperation(_:)) where !rows.isEmpty: dismiss()
        default: return false
        }
        return true
    }

    /// Puts a bang from the list in front of the words, ready for typing them.
    private func complete(_ row: Row) {
        field.stringValue = typed
        editor?.setSelectedRange(NSRange(location: (typed as NSString).length, length: 0))
        finish(String(row.text.dropFirst()))
        refresh()
    }

    private func refresh() {
        typed = field.stringValue
        choice = 0
        rows = localRows(typed)
        show()
    }

    private func move(_ step: Int) {
        choice = (choice + step + rows.count) % rows.count
        switch rows[choice].kind {
        case _ where choice == 0: field.stringValue = typed
        case .history: field.stringValue = rows[choice].url
        case .bang: field.stringValue = typed.prefix(upTo: typed.lastIndex(of: "!") ?? typed.endIndex) + rows[choice].text
        default: field.stringValue = rows[choice].text
        }
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        show()
    }

    func controlTextDidEndEditing(_ notification: Notification) { dismiss() }
}

/// `Wikipedia |` in front of the words, as Helium shows it.
@MainActor final class SiteLabel: NSView {
    private let label = NSTextField(labelWithString: "")
    private let line = NSBox()
    var name = "" { didSet { label.stringValue = name; isHidden = name.isEmpty; needsLayout = true; onChange?() } }
    var onChange: (() -> Void)?
    /// The room it takes, with the gap after it.
    var width: CGFloat { name.isEmpty ? 0 : min(label.intrinsicContentSize.width.rounded(.up) + 4, 200) + 17 }

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .controlAccentColor
        label.lineBreakMode = .byTruncatingTail
        line.boxType = .separator
        addSubview(label)
        addSubview(line)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 0, y: ((bounds.height - h) / 2).rounded(), width: bounds.width - 17, height: h)
        line.frame = NSRect(x: bounds.width - 9, y: 7, width: 1, height: bounds.height - 14)
    }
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
