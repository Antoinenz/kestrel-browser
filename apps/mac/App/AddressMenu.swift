import AppKit

extension AddressField {
    /// The system's own menu for text, with what a browser adds to it. The clipboard is only read now.
    @objc(textView:menu:forEvent:atIndex:)
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at index: Int) -> NSMenu? {
        arrange(menu)
        return menu
    }

    private func arrange(_ menu: NSMenu) {
        // After Paste, and after the group it is in.
        let paste = menu.items.firstIndex { $0.action == #selector(NSText.paste(_:)) }.map { $0 + 1 } ?? menu.items.count
        let end = menu.items[paste...].firstIndex(where: \.isSeparatorItem) ?? menu.items.count
        let whole = NSMenuItem(title: String(localized: "Always Show Full Addresses"), action: #selector(AppDelegate.toggleWholeAddress), keyEquivalent: "")
        whole.target = NSApp.delegate
        menu.insertItem(whole, at: end)
        menu.insertItem(.separator(), at: end)
        if let item = pasteAndGo() { menu.insertItem(item, at: paste) }
    }

    private func pasteAndGo() -> NSMenuItem? {
        let board = BrowserWindow.clipboard
        guard let omnibox = delegate as? Omnibox, board.availableType(from: [.string]) != nil, board.accessBehavior != .alwaysDeny else { return nil }
        // Looking at it now would make macOS ask the user, who may only want to copy.
        if board.accessBehavior == .ask {
            return .action(String(localized: "Paste and Go")) { if let text = Self.text(on: board) { omnibox.go(to: text) } }
        }
        guard let text = Self.text(on: board), let to = omnibox.core.resolve(text: text) else { return nil }
        let short = text.count > 40 ? text.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : text
        return .action(to.isSearch ? String(localized: "Paste and Search for “\(short)”") : String(localized: "Paste and Go to “\(short)”")) { omnibox.go(to: text) }
    }
    /// On one line.
    private static func text(on board: NSPasteboard) -> String? {
        let text = board.string(forType: .string)?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text?.isEmpty == false ? text : nil
    }
}

extension Omnibox {
    /// As if this text had been typed, with Return after it.
    func go(to text: String) {
        guard let url = core.resolve(text: text).flatMap({ URL(string: $0.url) }) else { return }
        dismiss()
        onGo?(url, false)
    }
}
