import AppKit

/// What a new tab shows in a private window: that it is one.
final class PrivatePage: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        addCentered([NSTextField.heading(String(localized: "Private Window")),
                     NSTextField.text(String(localized: "History, cookies and site data are forgotten when you close the last private window. Downloads stay."))])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.page.cgColor }
}

/// Shown instead of a page that stopped working or could not be opened.
final class MessagePage: NSView {
    private let title = NSTextField.heading("")
    private let detail = NSTextField.text("")
    private let button = NSButton(title: "", target: nil, action: nil)
    /// For a server that nobody vouches for.
    private let more = NSStackView()
    private let retry: () -> Void

    init(retry: @escaping () -> Void, goOn: Selector, showCertificate: Selector) {
        self.retry = retry
        super.init(frame: .zero)
        wantsLayer = true
        button.target = self
        button.action = #selector(again)
        button.controlSize = .large
        // To the window, which knows the tab.
        for (name, action) in [(String(localized: "Show Certificate…"), showCertificate), (String(localized: "Visit Anyway"), goOn)] {
            let button = NSButton(title: name, target: nil, action: action)
            (button.isBordered, button.contentTintColor) = (false, .linkColor)
            more.addArrangedSubview(button)
        }
        more.spacing = 20
        addCentered([title, detail, button, more])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.window.cgColor }

    func show(_ trouble: Tab.Trouble, isChanged: Bool) {
        more.isHidden = true
        switch trouble {
        case .crashed:
            title.stringValue = String(localized: "This page stopped working")
            detail.stringValue = String(localized: "It stopped twice in a short time, so it was not loaded again.")
            button.title = String(localized: "Load It Again")
        case .failed(let url, _, _?):
            let host = url.host() ?? ""
            title.stringValue = String(localized: "This connection is not private")
            detail.stringValue = isChanged
                ? String(localized: "\(host) has another certificate than when you decided to trust it, and your Mac doesn’t know the new one either. It may have been renewed. Or somebody pretends to be \(host), and could read what you send.")
                : String(localized: "Your Mac doesn’t trust the certificate of \(host), so somebody could pretend to be it and read what you send. Devices of your own, such as a router or a server at home, often have such a certificate. Go on only if you expected this.")
            button.title = String(localized: "Try Again")
            more.isHidden = false
        case .failed(let url, let reason, nil):
            title.stringValue = String(localized: "\(url.host() ?? url.lastPathComponent) can’t be opened")
            detail.stringValue = reason
            button.title = String(localized: "Try Again")
        }
    }
    @objc private func again() { retry() }
}

extension NSTextField {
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

extension NSView {
    @discardableResult func addCentered(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -30),
                                     stack.widthAnchor.constraint(lessThanOrEqualToConstant: 440), stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40)])
        return stack
    }
}
