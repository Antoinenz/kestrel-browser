import AppKit
import WebKit

/// Finds words in the page. Lies over its top trailing corner, like Helium's.
final class FindBar: NSView, NSTextFieldDelegate {
    private let field = NSTextField()
    private let result = NSTextField(labelWithString: "")
    private let previous = IconButton("chevron.up", String(localized: "Previous"), size: 11)
    private let next = IconButton("chevron.down", String(localized: "Next"), size: 11)
    private let done = IconButton("xmark", String(localized: "Close"), size: 9)
    private var find: Task<Void, Never>?
    /// The page to look in.
    var page: () -> WKWebView? = { nil }
    var onClose: () -> Void = {}
    static let size = NSSize(width: 330, height: 40)

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        shadow = NSShadow()
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 8
        field.placeholderString = String(localized: "Find in Page")
        field.font = .systemFont(ofSize: 13)
        (field.isBordered, field.drawsBackground, field.focusRingType) = (false, false, .none)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        result.font = .systemFont(ofSize: 11)
        result.textColor = .secondaryLabelColor
        for (button, action) in [(previous, #selector(back)), (next, #selector(forward)), (done, #selector(close))] {
            (button.target, button.action) = (self, action)
        }
        for view in [field, result, previous, next, done] { addSubview(view) }
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Look.window.cgColor
        layer?.borderColor = Look.hairline.cgColor
    }
    override func layout() {
        super.layout()
        let h = field.intrinsicContentSize.height, w = result.stringValue.isEmpty ? 0 : result.intrinsicContentSize.width.rounded(.up)
        lay(field, 12, ((bounds.height - h) / 2).rounded(), bounds.width - 12 - 92 - w - 6, h)
        lay(result, bounds.width - 92 - w, ((bounds.height - result.intrinsicContentSize.height) / 2).rounded(), w, result.intrinsicContentSize.height)
        for (i, button) in [previous, next, done].enumerated() { lay(button, bounds.width - 88 + CGFloat(i) * 28, 8, 24, 24) }
    }

    func open() {
        isHidden = false
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }
    @objc func close() {
        guard !isHidden else { return }
        find?.cancel()
        isHidden = true
        say("")
        onClose()
    }
    @objc func forward() { look(backwards: false) }
    @objc func back() { look(backwards: true) }

    private func look(backwards: Bool) {
        let words = field.stringValue
        guard let page = page(), !words.isEmpty else { return say("") }
        find?.cancel()
        find = Task {
            let c = WKFindConfiguration()
            c.backwards = backwards
            let found = try? await page.find(words, configuration: c).matchFound
            if !Task.isCancelled { say(found == false ? String(localized: "Not found") : "") }
        }
    }
    private func say(_ text: String) {
        guard result.stringValue != text else { return }
        result.stringValue = text
        needsLayout = true
    }

    #if DEBUG
    var says: String { result.stringValue }
    func look(for words: String) { field.stringValue = words; look(backwards: false) }
    #endif

    func controlTextDidChange(_ notification: Notification) { look(backwards: false) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): look(backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }
}
