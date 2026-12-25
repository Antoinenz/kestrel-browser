import AppKit

/// What a new tab shows: nothing, ready for typing. A private window says that it is one.
final class NewTabPage: NSView {
    init(isPrivate: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        guard isPrivate else { return }
        addCentered([NSTextField.heading(String(localized: "Private Window")),
                     NSTextField.text(String(localized: "History, cookies and site data are forgotten when you close the last private window. Downloads stay."))])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.window.cgColor }
}

/// Shown instead of a page that stopped working or could not be opened.
final class MessagePage: NSView {
    private let title = NSTextField.heading("")
    private let detail = NSTextField.text("")
    private let button = NSButton(title: "", target: nil, action: nil)
    private let retry: () -> Void

    init(retry: @escaping () -> Void) {
        self.retry = retry
        super.init(frame: .zero)
        wantsLayer = true
        button.target = self
        button.action = #selector(again)
        button.controlSize = .large
        addCentered([title, detail, button])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.window.cgColor }

    func show(_ trouble: Tab.Trouble) {
        switch trouble {
        case .crashed:
            title.stringValue = String(localized: "This page stopped working")
            detail.stringValue = String(localized: "It stopped twice in a short time, so it was not loaded again.")
            button.title = String(localized: "Load It Again")
        case .failed(let url, let reason):
            title.stringValue = String(localized: "\(url.host() ?? url.lastPathComponent) can’t be opened")
            detail.stringValue = reason
            button.title = String(localized: "Try Again")
        }
    }
    @objc private func again() { retry() }
}

private extension NSTextField {
    static func heading(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 20, weight: .semibold)
        label.alignment = .center
        return label
    }
    static func text(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        return label
    }
}

private extension NSView {
    func addCentered(_ views: [NSView]) {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -30),
                                     stack.widthAnchor.constraint(lessThanOrEqualToConstant: 440), stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40)])
    }
}
