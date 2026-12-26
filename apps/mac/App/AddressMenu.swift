import AppKit

extension AddressField {
    /// Only what is of use for an address. The system's own menu for text also has Siri, a search in Safari and spelling.
    /// The clipboard is only read now.
    @objc(textView:menu:forEvent:atIndex:)
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at index: Int) -> NSMenu? {
        let whole = NSMenuItem(title: String(localized: "Always Show Full Addresses"), action: #selector(AppDelegate.toggleWholeAddress), keyEquivalent: "")
        whole.target = NSApp.delegate
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = view
            return item
        }
        let menu = NSMenu([item(String(localized: "Cut"), #selector(NSText.cut)), item(String(localized: "Copy"), #selector(NSText.copy(_:))), item(String(localized: "Paste"), #selector(NSText.paste))]
            + [pasteAndGo()].compactMap(\.self) + [item(String(localized: "Delete"), #selector(NSText.delete)), .separator(), item(String(localized: "Select All"), #selector(NSText.selectAll)), .separator(), whole])
        menu.leaveOutSystemItems()
        return menu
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
