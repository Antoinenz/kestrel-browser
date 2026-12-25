import AppKit

extension NSView {
    /// Frames are written for left to right, and mirrored for languages that run the other way.
    func lay(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        view.frame = NSRect(x: isMirrored ? bounds.width - x - width : x, y: y, width: max(0, width), height: height)
    }
    var isMirrored: Bool { userInterfaceLayoutDirection == .rightToLeft }
}

/// Tabs, then toolbar, then page. The find bar and the suggestions lie over the page.
final class RootView: NSView {
    private let strip: NSView, bar: NSView, content: NSView, find: NSView, list: NSView
    init(strip: NSView, bar: NSView, content: NSView, find: NSView, list: NSView) {
        (self.strip, self.bar, self.content, self.find, self.list) = (strip, bar, content, find, list)
        super.init(frame: .zero)
        wantsLayer = true
        for view in [content, find, bar, strip, list] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.window.cgColor }

    override func layout() {
        super.layout()
        let (row, gap, width) = (Look.row, Look.gap, bounds.width - Look.gap * 2)
        lay(strip, gap, gap, width, row)
        lay(bar, gap, gap + row + gap, width, row)
        lay(content, gap, Look.header, width, bounds.height - Look.header - gap)
        lay(find, bounds.width - gap - 14 - FindBar.size.width, Look.header + 10, FindBar.size.width, FindBar.size.height)
        lay(list, gap + Toolbar.fieldStart, Look.header - 1, width - Toolbar.fieldStart, list.frame.height)
        // Centre the window buttons on the tab row.
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window?.standardWindowButton(kind), let bar = button.superview else { continue }
            button.setFrameOrigin(NSPoint(x: button.frame.minX, y: bar.bounds.height - gap - row / 2 - button.frame.height / 2))
        }
    }
}

/// Back, forward, reload and the address. Then downloads if there are any, and a new version if one is ready.
final class Toolbar: NSView {
    static let fieldStart = (Look.row + 2) * 3 + 4
    private let field: NSTextField
    private let site: SiteLabel
    private let box = NSView()
    private let back = IconButton("arrow.backward", String(localized: "Back"))
    private let forward = IconButton("arrow.forward", String(localized: "Forward"))
    private let reload = IconButton("arrow.clockwise", String(localized: "Reload"))
    private let downloads = IconButton("arrow.down.circle", String(localized: "Downloads"))
    private let update = UpdateButton()
    private let list: Downloads
    private let updater: Updater?
    private var isLoading = false

    init(browser: BrowserWindow) {
        (field, site, list, updater) = (browser.omnibox.field, browser.omnibox.site, browser.session.downloads, browser.session.updater)
        super.init(frame: .zero)
        box.wantsLayer = true
        box.layer?.cornerRadius = Look.corner
        for (button, action) in [(back, #selector(BrowserWindow.pageBack)), (forward, #selector(BrowserWindow.pageForward)), (reload, #selector(BrowserWindow.reloadOrStop))] {
            (button.target, button.action) = (browser, action)
            addSubview(button)
        }
        (downloads.target, downloads.action) = (self, #selector(showDownloads))
        (update.target, update.action) = (self, #selector(showUpdateMenu))
        addSubview(downloads)
        addSubview(update)
        addSubview(box)
        box.addSubview(field)
        box.addSubview(site)
        site.onChange = { [weak self] in self?.needsLayout = true }
        updateDownloads()
        showUpdate()
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(for tab: Tab) {
        back.isEnabled = tab.canGoBack
        forward.isEnabled = tab.webView?.canGoForward ?? false
        reload.isEnabled = tab.url != nil
        guard tab.isLoading != isLoading else { return }
        isLoading = tab.isLoading
        reload.show(isLoading ? "xmark" : "arrow.clockwise", isLoading ? String(localized: "Stop") : String(localized: "Reload"))
    }
    func updateDownloads() {
        downloads.isHidden = list.items.isEmpty
        downloads.show(list.isRunning ? "arrow.down.circle.dotted" : "arrow.down.circle", String(localized: "Downloads"))
        needsLayout = true
    }
    func showUpdate() {
        update.isHidden = updater?.ready == nil
        needsLayout = true
    }
    @objc private func showUpdateMenu() {
        guard let release = updater?.ready?.release else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = menu.addItem(withTitle: String(localized: "Version \(release.version) Is Ready"), action: nil, keyEquivalent: "")
        title.subtitle = String(localized: "It is put in place when you quit")
        title.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Relaunch Now"), action: #selector(AppDelegate.relaunchToUpdate), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: "What’s New"), action: #selector(AppDelegate.showNews), keyEquivalent: "")
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: update.bounds.maxY + 4), in: update)
    }
    @objc private func showDownloads() { list.menu().popUp(positioning: nil, at: NSPoint(x: 0, y: downloads.bounds.maxY + 4), in: downloads) }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { box.layer?.backgroundColor = Look.fill.cgColor }
    override func layout() {
        super.layout()
        for (i, b) in [back, forward, reload].enumerated() { lay(b, CGFloat(i) * (Look.row + 2), 0, Look.row, Look.row) }
        var end = bounds.width
        if !update.isHidden {
            let width = update.intrinsicContentSize.width + 20
            lay(update, end - width, 0, width, Look.row)
            end -= width + Look.gap
        }
        if !downloads.isHidden {
            lay(downloads, end - Look.row, 0, Look.row, Look.row)
            end -= Look.row + 2
        }
        lay(box, Self.fieldStart, 0, end - Self.fieldStart, Look.row)
        let h = field.intrinsicContentSize.height
        box.lay(site, 12, 0, site.width, Look.row)
        box.lay(field, 10 + site.width, ((Look.row - h) / 2).rounded(), box.bounds.width - 20 - site.width, h)
    }
}

/// A word in the accent colour, so it is noticed once and not in the way after that.
private final class UpdateButton: NSButton {
    init() {
        super.init(frame: .zero)
        isBordered = false
        attributedTitle = NSAttributedString(string: String(localized: "Update"), attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.controlAccentColor])
        toolTip = String(localized: "A new version is ready")
        wantsLayer = true
        layer?.cornerRadius = Look.corner
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(isHighlighted ? 0.25 : 0.14).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Look.corner, yRadius: Look.corner).fill()
        super.draw(dirtyRect)
    }
}

/// A borderless symbol that gets a rounded background under the pointer.
final class IconButton: NSButton {
    private var hovered = false { didSet { needsDisplay = true } }
    private let size: CGFloat
    init(_ symbol: String, _ name: String, size: CGFloat = 13) {
        self.size = size
        super.init(frame: .zero)
        show(symbol, name)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = size < 12 ? 5 : Look.corner
    }
    required init?(coder: NSCoder) { fatalError() }
    func show(_ symbol: String, _ name: String) {
        image = Look.symbol(symbol, name, size: size)
        toolTip = name
        setAccessibilityLabel(name)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        if hovered, isEnabled {
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: layer?.cornerRadius ?? 0, yRadius: layer?.cornerRadius ?? 0).fill()
        }
        super.draw(dirtyRect)
    }
}
