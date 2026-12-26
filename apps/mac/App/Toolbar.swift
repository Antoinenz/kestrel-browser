import AppKit

/// Laid out as in Helium: back, forward, reload, the address with what belongs to the site, then what belongs to the
/// browser. Extensions, downloads if there are any, the profile, a new version if one is ready, and the menu.
final class Toolbar: NSView {
    private unowned let browser: BrowserWindow
    private var omnibox: Omnibox { browser.omnibox }
    private let box = AddressBox()
    private let back = HoldButton("arrow.backward", String(localized: "Back"))
    private let forward = HoldButton("arrow.forward", String(localized: "Forward"))
    private let reload = HoldButton("arrow.clockwise", String(localized: "Reload"))
    private let site = IconButton("switch.2", String(localized: "About This Site"), size: 11)
    private let star = IconButton("star", String(localized: "Bookmark This Page"), size: 12)
    /// By extension. Kept while it runs, because its popup hangs on it.
    private var own: [(id: String, button: ExtensionButton)] = []
    private let extensions = IconButton("puzzlepiece.extension", String(localized: "Extensions"))
    private let downloads = IconButton("arrow.down.circle", String(localized: "Downloads"))
    private let profile = IconButton("person.crop.circle", String(localized: "Profile"))
    private let update = UpdateButton()
    private let more = IconButton("", "")
    private var isLoading = false

    init(browser: BrowserWindow) {
        self.browser = browser
        super.init(frame: .zero)
        box.field = omnibox.field
        for (button, action) in [(back, #selector(BrowserWindow.pageBack)), (forward, #selector(BrowserWindow.pageForward)),
                                 (reload, #selector(BrowserWindow.reloadOrStop)), (star, #selector(BrowserWindow.bookmarkPage))] {
            (button.target, button.action) = (browser, action)
        }
        back.makeMenu = { [weak browser] in browser?.travelMenu(isBack: true) ?? NSMenu() }
        forward.makeMenu = { [weak browser] in browser?.travelMenu(isBack: false) ?? NSMenu() }
        reload.makeMenu = { [weak browser] in browser?.reloadMenu() ?? NSMenu() }
        site.opensMenu(self, #selector(openSite))
        extensions.opensMenu(self, #selector(openExtensions))
        downloads.opensMenu(self, #selector(openDownloads))
        profile.opensMenu(self, #selector(openProfile))
        more.show(Self.dots, String(localized: "Menu"))
        more.opensMenu(self, #selector(openMenu))
        (update.target, update.action) = (self, #selector(openUpdate))
        for view in [back, forward, reload, box, extensions, downloads, profile, update, more] { addSubview(view) }
        for view in [site, omnibox.sign, omnibox.site, omnibox.hint, omnibox.field, star] { box.addSubview(view) }
        omnibox.site.onChange = { [weak self] in self?.needsLayout = true }
        omnibox.onChange = { [weak self] in self?.needsLayout = true }
        showDownloads()
        showUpdate()
        showExtensions()
        showProfile()
        followSettings()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: What it shows

    func update(for tab: Tab) {
        back.isEnabled = tab.canGoBack
        forward.isEnabled = tab.webView?.canGoForward ?? false
        reload.isEnabled = tab.url != nil
        showStar()
        if tab.isLoading != isLoading {
            isLoading = tab.isLoading
            reload.show(isLoading ? "xmark" : "arrow.clockwise", isLoading ? String(localized: "Stop") : String(localized: "Reload"))
        }
        needsLayout = true
    }
    func showStar() {
        let isMarked = browser.isBookmarked
        star.show(isMarked ? "star.fill" : "star", isMarked ? String(localized: "Remove Bookmark") : String(localized: "Bookmark This Page"))
        star.contentTintColor = isMarked ? .controlAccentColor : nil
    }
    func showExtensions() {
        guard let all = browser.profile.extensions else { return }
        let shown = all.known.filter { $0.isInToolbar && (all.running[$0.id] != nil || all.restarting.contains($0.id)) }
        for old in own where !shown.contains(where: { $0.id == old.id }) { old.button.removeFromSuperview() }
        own = shown.map { one in
            let button = own.first { $0.id == one.id }?.button ?? {
                let new = ExtensionButton("", "")
                (new.target, new.action, new.identifier) = (self, #selector(useExtension), .init(one.id))
                new.makeMenu = { [weak self] in self?.browser.menu(forExtension: one.id) }
                addSubview(new)
                return new
            }()
            guard !all.restarting.contains(one.id) else {
                (button.badge, button.isEnabled) = ("", false)
                return (one.id, button)
            }
            let action = all.running[one.id]?.action(for: browser.selected)
            button.show(all.icon(one, for: browser.selected), action?.label.isEmpty == false ? action!.label : one.name)
            button.badge = action?.badgeText ?? ""
            button.isEnabled = action?.isEnabled ?? true
            return (one.id, button)
        }
        needsLayout = true
    }
    func button(for id: String) -> NSView { own.first { $0.id == id }?.button ?? (extensions.isHidden ? more : extensions) }
    @objc private func useExtension(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let button = sender as? ExtensionButton else { return }
        // A second click closes the popup. The press has often closed it already, as any click beside it does.
        if browser.profile.extensions?.closePopup(of: id, since: button.pressed) == true { return }
        browser.profile.extensions?.running[id]?.performAction(for: browser.selected)
    }
    func showDownloads() {
        downloads.isHidden = browser.session.downloads.items.isEmpty
        downloads.show(browser.session.downloads.isRunning ? "arrow.down.circle.dotted" : "arrow.down.circle", String(localized: "Downloads"))
        needsLayout = true
    }
    func showProfile() {
        let all = browser.session.profiles
        if browser.profile.id == nil { profile.show("hand.raised.circle", String(localized: "Private Window")) }
        else if let info = all[browser.profile.id] { profile.show(all.picture(info, 20), info.name) }
        else { profile.show("person.crop.circle", String(localized: "Profile")) }
    }
    func showUpdate() {
        update.isHidden = browser.session.updater?.ready == nil
        needsLayout = true
    }
    func followSettings() {
        extensions.isHidden = !Settings.showsExtensions
        profile.isHidden = !Settings.showsProfile
        needsLayout = true
    }

    // MARK: Menus

    @objc private func openSite() { site.open(browser.siteMenu()) }
    @objc private func openExtensions() { extensions.open(browser.extensionsMenu()) }
    @objc private func openDownloads() { downloads.open(browser.session.downloads.menu()) }
    @objc private func openProfile() { profile.open(browser.profileMenu()) }
    @objc private func openMenu() { more.open(browser.menu()) }
    @objc private func openUpdate() {
        guard let release = browser.session.updater?.ready?.release else { return }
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

    /// Three dots, one above the other.
    private static let dots: NSImage = {
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { _ in
            NSColor.black.setFill()
            for y in [1.7, 7, 12.3] { NSBezierPath(ovalIn: NSRect(x: 7 - 1.4, y: y - 1.4, width: 2.8, height: 2.8)).fill() }
            return true
        }
        image.isTemplate = true
        return image
    }()

    // MARK: Layout

    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }

    override func layout() {
        super.layout()
        let (row, step) = (Look.row, Look.row + 2)
        for (i, b) in [back, forward, reload].enumerated() { lay(b, CGFloat(i) * step, 0, row, row) }
        // From the end towards the address, which takes what is left.
        var end = bounds.width
        let trailing: [NSView] = [more, update, profile, downloads, extensions] + own.reversed().map(\.button)
        for view in trailing where !view.isHidden {
            let width = view === update ? update.intrinsicContentSize.width + 20 : row
            lay(view, end - width, 0, width, row)
            end -= width + 2
        }
        let start = step * 3 + 4
        lay(box, start, 0, end - 2 - start, row)

        // The list is one piece with the field and has no ring, so there is none while it is open.
        box.hasRing = omnibox.isEditing && omnibox.list.isHidden && (window?.isKeyWindow == true || Session.isCheck)
        // Only pages have a site and can be bookmarked. While typing, what Return would do is in the place of the site.
        let isPage = browser.selected?.url != nil
        site.isHidden = !isPage || omnibox.isTyping
        omnibox.sign.isHidden = !site.isHidden
        star.isHidden = !isPage || !Settings.showsStar
        let label = omnibox.site, from: CGFloat = 30, to = box.bounds.width - (star.isHidden ? 10 : 30)
        let h = omnibox.field.intrinsicContentSize.height
        box.lay(site, 3, 3, row - 6, row - 6)
        box.lay(omnibox.sign, 8, (row - 16) / 2, 16, 16)
        box.lay(star, box.bounds.width - row + 3, 3, row - 6, row - 6)
        box.lay(label, from + 2, 0, label.width, row)
        box.lay(omnibox.field, from + label.width, ((row - h) / 2).rounded(), to - from - label.width, h)
        // Right behind the text, if there is room for some of it.
        let hint = omnibox.hint, text = (omnibox.field.stringValue as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width.rounded(.up)
        let behind = omnibox.field.frame.width - text - 10
        hint.isHidden = hint.stringValue.isEmpty || behind < 40 || isMirrored
        if !hint.isHidden { box.lay(hint, from + label.width + text + 6, omnibox.field.frame.minY, min(behind, hint.intrinsicContentSize.width.rounded(.up) + 6), h) }
        // The suggestions hang down from the address, over the page.
        omnibox.list.frame = NSRect(x: frame.minX + box.frame.minX, y: frame.minY, width: box.frame.width, height: omnibox.list.frame.height)
    }
}

/// What the address and its buttons lie on. All of it leads to the text, not only the line in the middle.
final class AddressBox: NSView {
    weak var field: AddressField?
    var hasRing = false { didSet { if hasRing != oldValue { needsDisplay = true } } }
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.corner
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Look.fill.cgColor
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = hasRing ? 2 : 0
    }
    override func mouseDown(with event: NSEvent) {
        guard let field else { return }
        // In a text that is being typed, this places the insertion point.
        if let editor = field.currentEditor() { editor.mouseDown(with: event) } else { field.mouseDown(with: event) }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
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
class IconButton: NSButton {
    private var hovered = false { didSet { needsDisplay = true } }
    /// Its menu is open.
    var isOpen = false { didSet { needsDisplay = true } }
    private let size: CGFloat
    init(_ symbol: String, _ name: String, size: CGFloat = 13) {
        self.size = size
        super.init(frame: .zero)
        if !symbol.isEmpty { show(symbol, name) }
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = size < 12 ? 5 : Look.corner
    }
    required init?(coder: NSCoder) { fatalError() }
    func show(_ symbol: String, _ name: String) { show(Look.symbol(symbol, name, size: size), name) }
    func show(_ image: NSImage?, _ name: String) {
        self.image = image
        toolTip = name
        setAccessibilityLabel(name)
    }
    /// Opens when pressed, like every menu on the Mac.
    func opensMenu(_ target: AnyObject, _ action: Selector) {
        (self.target, self.action) = (target, action)
        sendAction(on: .leftMouseDown)
        setAccessibilityRole(.menuButton)
    }
    /// Below the button, on the side where there is room.
    func open(_ menu: NSMenu) {
        let end = isMirrored ? 0 : bounds.width - menu.size.width
        let start = isMirrored ? bounds.width - menu.size.width : 0
        let isLate = (superview.map { $0.convert(frame, to: nil).midX } ?? 0) > (window?.frame.width ?? 0) / 2
        isOpen = true
        menu.popUp(positioning: nil, at: NSPoint(x: isLate != isMirrored ? end : start, y: isFlipped ? bounds.maxY + 4 : -4), in: self)
        (isOpen, hovered) = (false, false)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }
    /// Grey while another window is in front, like the window buttons.
    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let new { NotificationCenter.default.addObserver(self, selector: #selector(followWindow), name: name, object: new) }
        }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); followWindow() }
    /// Menus have buttons too, but are never the main window. In checks every window is behind another one.
    @objc private func followWindow() { alphaValue = window?.canBecomeMain == true && window?.isMainWindow == false && !Session.isCheck ? 0.45 : 1 }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        let isPressed = isOpen || isHighlighted
        if hovered || isPressed, isEnabled {
            NSColor.labelColor.withAlphaComponent(isPressed ? 0.18 : 0.09).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: layer?.cornerRadius ?? 0, yRadius: layer?.cornerRadius ?? 0).fill()
        }
        super.draw(dirtyRect)
    }
}

/// The button of an extension, with the few letters it may show, such as how much was blocked.
final class ExtensionButton: IconButton {
    var badge = "" { didSet { if badge != oldValue { needsDisplay = true } } }
    var makeMenu: (() -> NSMenu?)?
    /// When the mouse button went down on it. Seconds since the Mac started.
    private(set) var pressed: TimeInterval = .infinity
    override func mouseDown(with event: NSEvent) {
        pressed = event.timestamp
        super.mouseDown(with: event)
        pressed = .infinity
    }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !badge.isEmpty else { return }
        let text = NSAttributedString(string: String(badge.prefix(4)), attributes: [.font: NSFont.systemFont(ofSize: 8, weight: .semibold), .foregroundColor: NSColor.white])
        let size = text.size(), width = max(12, size.width + 6)
        let box = NSRect(x: min(bounds.width - width, bounds.midX), y: isFlipped ? bounds.height - 12 : 0, width: width, height: 12)
        NSColor(white: 0.35, alpha: 1).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        text.draw(at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2))
    }
}
