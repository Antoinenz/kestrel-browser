import AppKit
import BrowserCore

/// At rest it shows the address without what every address has, and the site's name stands out. A click selects all of that
/// without moving it, and who then clicks into it, or uses the arrow keys, gets the whole address.
final class AddressField: NSTextField {
    var address: URL? {
        didSet {
            guard address != oldValue else { return }
            if currentEditor() == nil { rest() }
            // Nobody has done anything with it yet, so it can follow the page.
            else if isUntouched, isShort, !stringValue.isEmpty { begin() }
        }
    }
    var onFocus: ((Bool) -> Void)?
    /// The address of the page is in it, as it was: nothing typed or deleted yet.
    private(set) var isUntouched = false
    /// Not all of the address is shown.
    private var isShort = false

    override class var cellClass: AnyClass? { get { AddressCell.self } set {} }
    private var editor: AddressEditor? { currentEditor() as? AddressEditor }

    private func shown(isShort: Bool) -> ShownAddress? { address.map { showAddress(address: $0.absoluteString, isShort: isShort) } }

    /// Without the keyboard.
    private func rest() {
        (isUntouched, isShort) = (false, false)
        guard let shown = shown(isShort: !Settings.showsWholeAddress) else { return stringValue = "" }
        cell?.isScrollable = false
        let style = NSMutableParagraphStyle()
        (style.lineBreakMode, style.alignment, style.baseWritingDirection) = (.byTruncatingTail, alignment, baseWritingDirection)
        let text = NSMutableAttributedString(string: shown.text, attributes: [.font: font!, .paragraphStyle: style, .foregroundColor: NSColor.labelColor])
        Self.tint(text, shown.host)
        attributedStringValue = text
    }
    func followSettings() { if currentEditor() == nil { rest() } }

    /// Dims what is around the name of the site.
    private static func tint(_ text: NSMutableAttributedString, _ host: Span?) {
        let all = NSRange(location: 0, length: text.length)
        let isPlace = host.map { $0.length > 0 && Int($0.start + $0.length) <= text.length } ?? false
        text.addAttribute(.foregroundColor, value: isPlace ? NSColor.secondaryLabelColor : .labelColor, range: all)
        if isPlace, let host { text.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: Int(host.start), length: Int(host.length))) }
    }
    /// The same while typing, if the text is an address.
    func tint(isAddress: Bool) {
        // Letters that are still being put together have marks of their own.
        guard let editor, let text = editor.textStorage, !editor.hasMarkedText() else { return }
        text.beginEditing()
        Self.tint(text, isAddress ? siteIn(typed: editor.string) : nil)
        text.endEditing()
        editor.typingAttributes[.foregroundColor] = NSColor.labelColor
    }

    override func becomeFirstResponder() -> Bool {
        // Plain, or the text being typed would look like that at rest.
        stringValue = ""
        cell?.isScrollable = true
        let done = super.becomeFirstResponder()
        begin()
        if done { onFocus?(true) }
        return done
    }
    private func begin() {
        isShort = !Settings.showsWholeAddress
        stringValue = shown(isShort: isShort)?.text ?? ""
        isUntouched = address != nil
        editor?.whole = { [weak self] in self.flatMap { $0.isUntouched ? $0.address?.absoluteString : nil } }
        editor?.onSelect = { [weak self] in self?.selectionChanged() }
        tint(isAddress: isUntouched)
        editor?.selectAll(nil)
    }
    override func textDidChange(_ notification: Notification) {
        (isUntouched, isShort) = (false, false)
        super.textDidChange(notification)
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        rest()
        onFocus?(false)
    }

    /// Who wants to change something in the address needs to see all of it.
    private func selectionChanged() {
        guard isShort, isUntouched, let editor else { return }
        let before = editor.string as NSString, at = editor.selectedRange()
        // Typing moves the insertion point, too, and this hears of it before it hears of the new text.
        guard at.length < before.length, before as String == shown(isShort: true)?.text, let whole = shown(isShort: false) else { return }
        isShort = false
        // What was left out is in front, except for a slash at the end.
        let host = siteIn(typed: before as String), left = Int(whole.host.start + whole.host.length) - Int(host.start + host.length)
        let end = (whole.text as NSString).length
        func moved(_ i: Int) -> Int { i == 0 && at.length == 0 ? 0 : i == before.length ? end : min(i + left, end) }
        let new = NSRange(location: moved(at.location), length: moved(NSMaxRange(at)) - moved(at.location))
        stringValue = whole.text
        tint(isAddress: true)
        editor.setSelectedRange(new)
        editor.scrollRangeToVisible(new)
    }

    /// The first click selects all of it. Pulling selects a part, as in any text.
    override func mouseDown(with event: NSEvent) {
        guard currentEditor() == nil, let window else { return super.mouseDown(with: event) }
        window.makeFirstResponder(self)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { return }
            guard hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) > 3 else { continue }
            // The editor goes on from where the button went down.
            window.postEvent(next, atStart: true)
            editor?.mouseDown(with: event)
            return
        }
    }
}

private final class AddressCell: NSTextFieldCell {
    private lazy var editor: AddressEditor = {
        let editor = AddressEditor()
        editor.isFieldEditor = true
        editor.selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor, .foregroundColor: NSColor.selectedTextColor]
        return editor
    }()
    override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
}

/// What the address is typed in. Whoever copies all of the address gets it as it is, and not the short one that is shown.
final class AddressEditor: NSTextView {
    var whole: () -> String? = { nil }
    var onSelect: (() -> Void)?

    override func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard selectedRange() == NSRange(location: 0, length: (string as NSString).length), let whole = whole() else { return super.writeSelection(to: board, types: types) }
        board.declareTypes([.string], owner: nil)
        return board.setString(whole, forType: .string)
    }
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting { onSelect?() }
    }
}

/// The address field and its list. What is known here is ready within the keystroke, and completes the address in the
/// field. The search engine's suggestions are added when they arrive.
final class Omnibox: NSObject, NSTextFieldDelegate {
    let field = AddressField()
    let list = SuggestionList()
    /// The site of a finished bang, shown in front of the words. Otherwise a warning about an unencrypted page.
    let site = SiteLabel()
    /// What Return would open, behind the text: the name of the site, or that it is a search.
    let hint = NSTextField(labelWithString: "")
    /// At the start of the field while typing: a magnifier, or the icon of the site that would open.
    let sign = NSImageView()
    /// Something beside the text changed.
    var onChange: (() -> Void)?
    /// The address, and whether it goes in a new tab.
    var onGo: ((URL, Bool) -> Void)?
    /// For checks, so that they do not depend on what a search engine answers.
    var isOffline = false
    /// The other tabs of this profile.
    var openTabs: () -> [Tab] = { [] }
    var onSwitch: ((UInt64) -> Void)?
    /// The user is done here and wants to be back in the page.
    var onLeave: (() -> Void)?
    let core: Core
    private let icons: Icons
    /// What is typed there is nobody's business.
    private let isPrivate: Bool
    private var bang: String?
    private var rows: [Row] = []
    private var choice = 0
    private var typed = ""
    /// What the field held when the rows were made for it, so that a fast Return never uses old ones.
    private var shown = ""
    /// The search engine's last suggestions. Those that still fit stay until the next ones are here, so the list keeps calm.
    private var suggested: (text: String, words: [String]) = ("", [])
    private var request: Task<Void, Never>?
    private(set) var isEditing = false
    /// The field holds something else than the address of the page, so what is beside it is about that.
    var isTyping: Bool { isEditing && !field.isUntouched }

    init(core: Core, icons: Icons, isPrivate: Bool) {
        (self.core, self.icons, self.isPrivate) = (core, icons, isPrivate)
        super.init()
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        sign.contentTintColor = .secondaryLabelColor
        list.icon = { [icons] in icons.icon(for: $0) }
        invite()
        field.setAccessibilityLabel(String(localized: "Address"))
        field.font = .systemFont(ofSize: 13)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.onFocus = { [weak self] in self?.isEditing = $0; self?.warn(); self?.explain() }
        list.isHidden = true
        list.onPick = { [weak self] in self?.go($0) }
        explain()
    }

    /// The address of the page in front.
    func show(_ url: URL?) {
        field.address = url
        warn()
    }
    func followSettings() {
        field.followSettings()
        invite()
    }
    private func invite() { field.placeholderString = String(localized: "Search \(Settings.engine) or type an address") }
    private func warn() {
        guard bang == nil else { return }
        let host = field.address?.host() ?? ""
        let isOpen = field.address?.scheme == "http" && host != "localhost" && !host.hasPrefix("127.") && !host.hasSuffix(".localhost")
        site.show(isOpen && !isTyping ? String(localized: "Not Secure") : "", isWarning: true)
    }

    func controlTextDidChange(_ notification: Notification) {
        takeFinishedBang()
        let before = typed
        typed = field.stringValue
        warn()
        // Deleting must not bring back what was deleted.
        refresh(completing: typed.count > before.count || !before.hasPrefix(typed))
        request?.cancel()
        // Words meant for another site are not the search engine's business, and neither is a whole address.
        guard Settings.suggestsSearches, !isOffline, !isPrivate, bang == nil, let first = core.resolve(text: typed), first.isSearch, first.site == nil,
              !rows.contains(where: { $0.kind == .bang }) else { suggested = ("", []); return }
        let text = typed
        request = Task {
            guard let url = core.searchSuggestionsUrl(text: text).flatMap(URL.init(string:)),
                  let (data, _) = try? await OpenProfile.web.data(from: url), !Task.isCancelled, typed == text else { return }
            suggest(core.parseSearchSuggestions(reply: data))
        }
    }

    /// Adds them after the words themselves. What is chosen stays chosen.
    func suggest(_ new: [String]) {
        suggested = (typed, new)
        let chosen = rows.indices.contains(choice) ? rows[choice] : nil
        rows = localRows(typed, completing: rows.first?.kind == .site)
        choice = chosen.flatMap(rows.firstIndex) ?? 0
        show()
    }

    private func localRows(_ text: String, completing: Bool) -> [Row] {
        guard let first = core.resolve(text: bang.map { "!\($0) \(text)" } ?? text) else { return [] }
        if let site = first.site {
            let head = first.isSearch ? Row(kind: .search, text: first.words, detail: String(localized: "Search \(site)"), url: first.url)
                : Row(kind: .go, text: site, detail: String(localized: "Open"), url: first.url)
            // The first one can be the site that Return opens already.
            return [head] + (bang == nil ? bangs(text, but: site) : [])
        }
        let own = Row(kind: first.isSearch ? .search : .go, text: text, detail: first.isSearch ? "" : String(localized: "Open"), url: first.url)
        let bangs = bangs(text, but: nil)
        guard bang == nil, bangs.isEmpty else { return [own] + bangs }

        var rows = [own], used: Set<String> = [own.url]
        if Settings.suggestsHistory, let site = core.complete(text: text), completing || site.text.lowercased() == text.lowercased() {
            let head = Row(kind: .site, text: site.title.isEmpty ? site.text : site.title, detail: site.text, url: site.url)
            // The whole address of the site is not worth a second row.
            rows = first.isSearch ? [head, Row(kind: .search, text: text, url: first.url)] : site.text.lowercased() == text.lowercased() ? [head] : [head, own]
            used.insert(site.url)
        }
        if first.isSearch {
            let fits = suggested.words.filter { $0.lowercased() != text.lowercased() && (suggested.text == text || $0.lowercased().hasPrefix(text.lowercased())) }
            rows += fits.prefix(5).map { Row(kind: .search, text: $0, url: core.searchUrl(text: $0)) }
        }
        let words = text.split(separator: " ")
        for tab in openTabs() {
            guard let url = tab.url?.absoluteString, words.allSatisfy({ tab.title.localizedStandardContains($0) || url.localizedStandardContains($0) }) else { continue }
            guard used.insert(url).inserted else { continue }
            rows.append(Row(kind: .tab, text: tab.title, detail: Self.short(url), url: url, tab: tab.id))
            if rows.count(where: { $0.kind == .tab }) == 2 { break }
        }
        guard Settings.suggestsHistory else { return rows }
        return rows + core.suggest(text: text, limit: 6).filter { used.insert($0.url).inserted }.prefix(4).map {
            Row(kind: .page, text: $0.title.isEmpty ? Self.short($0.url) : $0.title, detail: Self.short($0.url) + " • " + Self.when($0), url: $0.url, isBookmark: $0.isBookmark)
        }
    }
    private func bangs(_ text: String, but site: String?) -> [Row] {
        guard bang == nil else { return [] }
        return core.matchingBangs(text: text, limit: 6).filter { $0.site != site }.prefix(5).map { Row(kind: .bang, text: "!" + $0.trigger, detail: $0.site) }
    }
    /// Without what every address has.
    static func short(_ url: String) -> String {
        guard let parts = URL(string: url), let host = parts.host() else { return url }
        let path = parts.path(percentEncoded: false)
        return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + (path == "/" ? "" : path)
    }
    private static func when(_ page: BrowserCore.Page) -> String {
        if page.lastVisit == 0 { return String(localized: "Bookmark") }
        let now = Date.now, last = min(Date(timeIntervalSince1970: Double(page.lastVisit)), now)
        let ago = now.timeIntervalSince(last) < 60 ? String(localized: "just now") : last.formatted(.relative(presentation: .numeric))
        return String(localized: "Visited \(ago)")
    }

    private func show() {
        rows = list.fitting(rows, typed: typed)
        shown = field.stringValue
        list.show(rows, choice: choice, typed: typed)
        explain()
    }

    /// Says beside the text what Return would do.
    private func explain() {
        let row = rows.indices.contains(choice) ? rows[choice] : nil
        let text = switch row?.kind {
        case .site?, .page?, .tab?: row!.text == field.stringValue ? "" : row!.text
        case .search? where bang == nil: String(localized: "Search \(Settings.engine)")
        default: ""
        }
        hint.stringValue = text.isEmpty ? "" : "– " + text
        let isPlace = row.map { $0.kind != .search && $0.kind != .bang } ?? false
        field.tint(isAddress: field.isUntouched || isPlace)
        sign.image = isPlace ? icons.icon(for: URL(string: row!.url)) ?? Look.symbol("globe", "", size: 12) : Look.symbol("magnifyingglass", "", size: 12)
        onChange?()
    }

    func dismiss() {
        request?.cancel()
        setBang(nil)
        (rows, suggested, choice) = ([], ("", []), 0)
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
        if trigger == nil { warn() } else { site.show(name) }
    }

    /// Delete at the start of the words turns the site's name back into the bang.
    private func undoBang() -> Bool {
        guard let bang, let editor, editor.selectedRange() == NSRange(location: 0, length: 0) else { return false }
        setBang(nil)
        field.stringValue = "!\(bang) \(field.stringValue)"
        editor.setSelectedRange(NSRange(location: (bang as NSString).length + 1, length: 0))
        typed = field.stringValue
        refresh(completing: false)
        return true
    }

    private func go(_ row: Row, inNewTab: Bool = false) {
        if row.kind == .bang { return complete(row) }
        dismiss()
        switch row.kind {
        case .search: Trail.add("searched")
        case .tab: Trail.add("went to an open tab")
        case .page, .site: Trail.add("opened a suggested page")
        default: Trail.add("opened an address")
        }
        if let tab = row.tab, !inNewTab { onSwitch?(tab); return }
        if let url = URL(string: row.url) { onGo?(url, inNewTab) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            if field.isUntouched, let url = field.address?.absoluteString {
                go(Row(kind: .go, text: url, url: url), inNewTab: selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
            } else if let row = shown == field.stringValue && rows.indices.contains(choice) ? rows[choice] : localRows(field.stringValue, completing: false).first {
                // The second one is Return with Option.
                go(row, inNewTab: selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
            }
        case #selector(NSResponder.insertTab(_:)) where rows.contains { $0.kind == .bang }:
            complete(rows[choice].kind == .bang ? rows[choice] : rows.first { $0.kind == .bang }!)
        case #selector(NSResponder.deleteBackward(_:)): return undoBang()
        case #selector(NSResponder.moveDown(_:)) where !rows.isEmpty: move(1)
        case #selector(NSResponder.moveUp(_:)) where !rows.isEmpty: move(-1)
        case #selector(NSResponder.cancelOperation(_:)) where !rows.isEmpty:
            put(typed)
            dismiss()
        case #selector(NSResponder.cancelOperation(_:)): onLeave?()
        default: return false
        }
        return true
    }

    /// Puts a bang from the list in front of the words, ready for typing them.
    private func complete(_ row: Row) {
        field.stringValue = typed
        editor?.setSelectedRange(NSRange(location: (typed as NSString).length, length: 0))
        finish(String(row.text.dropFirst()))
        typed = field.stringValue
        refresh(completing: false)
    }

    /// Makes the rows for what is typed, and writes the rest of the address behind it if there is one.
    private func refresh(completing: Bool) {
        choice = 0
        let isPlain = editor.map { !$0.hasMarkedText() && $0.selectedRange() == NSRange(location: ($0.string as NSString).length, length: 0) } ?? false
        rows = localRows(typed, completing: completing && isPlain)
        if completing, isPlain, let head = rows.first, head.kind == .site, head.detail.count > typed.count { put(head.detail, keeping: typed) }
        show()
    }
    /// The rest is selected, so typing goes on as if it were not there.
    private func put(_ text: String, keeping typed: String? = nil) {
        field.stringValue = text
        let end = (text as NSString).length, start = typed.map { ($0 as NSString).length } ?? end
        editor?.setSelectedRange(NSRange(location: start, length: end - start))
    }

    private func move(_ step: Int) {
        choice = (choice + step + rows.count) % rows.count
        let row = rows[choice]
        switch row.kind {
        case .site where choice == 0: put(row.detail, keeping: typed)
        case _ where choice == 0: put(typed)
        case .page, .tab, .go, .site: put(row.url)
        case .bang: put(typed.prefix(upTo: typed.lastIndex(of: "!") ?? typed.endIndex) + row.text)
        case .search: put(row.text)
        }
        show()
    }

    func controlTextDidEndEditing(_ notification: Notification) { dismiss() }
}

/// `Wikipedia |` in front of the words, as Helium shows it.
final class SiteLabel: NSView {
    private let label = NSTextField(labelWithString: "")
    private let line = NSBox()
    private var name = ""
    var onChange: (() -> Void)?
    /// The room it takes, with the gap after it.
    var width: CGFloat { name.isEmpty ? 0 : min(label.intrinsicContentSize.width.rounded(.up) + 4, 200) + 17 }

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        line.boxType = .separator
        addSubview(label)
        addSubview(line)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ name: String, isWarning: Bool = false) {
        guard name != self.name else { return }
        self.name = name
        label.stringValue = name
        label.textColor = isWarning ? .secondaryLabelColor : .controlAccentColor
        isHidden = name.isEmpty
        needsLayout = true
        onChange?()
    }
    override func layout() {
        super.layout()
        let h = label.intrinsicContentSize.height
        lay(label, 0, ((bounds.height - h) / 2).rounded(), bounds.width - 17, h)
        lay(line, bounds.width - 9, 7, 1, bounds.height - 14)
    }
}
