import AppKit
import Observation
import WebKit

/// The extensions of one profile: those made for Safari that are installed on this Mac, and folders or ZIP files the
/// user added. Private windows have none.
@Observable final class Extensions: NSObject {
    /// One the user has turned on at least once. Kept in a file, because WebKit remembers an extension's data but not the extension.
    struct Known: Codable, Identifiable {
        /// What websites and WebKit call it. For Safari's it is `bundle id (team id)`, and Proton's website only talks to exactly that.
        let id: String
        var path: String
        /// The address of its own pages. If this changed, the extension would lose its data.
        let base: UUID
        var name: String
        var isOn = true, isInToolbar = true
        /// Granted later, on top of what it asked for when it was turned on.
        var permissions: Set<String> = [], sites: Set<String> = []
        var isFromSafari: Bool { path.hasSuffix(".appex") }
    }
    private(set) var known: [Known] = []
    /// Those that run, in the order of `known`.
    private(set) var running: [String: WKWebExtensionContext] = [:]
    /// Why one does not run.
    private(set) var troubles: [String: String] = [:]
    /// Those that stop and start again right now. Their buttons keep their place.
    private(set) var restarting: Set<String> = []

    @ObservationIgnored let controller: WKWebExtensionController
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var starting: Task<Void, Never>?
    /// The popup that was opened last, and when it closed. Seconds since the Mac started.
    @ObservationIgnored private var popup: (id: String, popover: NSPopover?, closed: TimeInterval?)?
    /// The windows of this profile, the front one first.
    @ObservationIgnored var windows: () -> [BrowserWindow] = { [] }
    @ObservationIgnored var openWindow: () -> BrowserWindow? = { nil }

    /// Without an identifier nothing is kept, for checks.
    init(id: UUID?, store: WKWebsiteDataStore, file: URL?) {
        let configuration: WKWebExtensionController.Configuration = id.map { .init(identifier: $0) } ?? .nonPersistent()
        configuration.defaultWebsiteDataStore = store
        controller = WKWebExtensionController(configuration: configuration)
        self.file = file
        super.init()
        controller.delegate = self
        if let file, let data = try? Data(contentsOf: file) { known = (try? JSONDecoder().decode([Known].self, from: data)) ?? [] }
        guard known.contains(where: \.isOn) else { return }
        starting = Task {
            // One after the other, because reading their rules takes a lot of memory.
            for one in known where one.isOn && !Task.isCancelled { await run(one) }
        }
    }

    /// Pages wait for this, so that extensions see them from the start. Never for long.
    func ready() async {
        guard let starting else { return }
        await within(.seconds(1)) { await starting.value }
        self.starting = nil
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(known) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
    private func change(_ id: String, _ change: (inout Known) -> Void) {
        guard let i = known.firstIndex(where: { $0.id == id }) else { return }
        change(&known[i])
        save()
        showButtons()
    }
    func showButtons() { windows().forEach { $0.showExtensions() } }

    // MARK: Turning on and off

    static func read(_ path: String) async throws -> WKWebExtension {
        if path.hasSuffix(".appex") {
            guard let bundle = Bundle(path: path) else { throw CocoaError(.fileNoSuchFile) }
            return try await WKWebExtension(appExtensionBundle: bundle)
        }
        return try await WKWebExtension(resourceBaseURL: URL(filePath: path))
    }

    private func run(_ one: Known) async {
        guard running[one.id] == nil else { return }
        do {
            let context = WKWebExtensionContext(for: try await Self.read(one.path))
            context.uniqueIdentifier = one.id
            context.baseURL = URL(string: "webkit-extension://\(one.base.uuidString.lowercased())")!
            context.isInspectable = true
            // The user agreed to these when turning it on.
            for permission in context.webExtension.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: permission) }
            for pattern in context.webExtension.allRequestedMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
            for permission in one.permissions { context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(permission)) }
            for site in one.sites { if let pattern = try? WKWebExtension.MatchPattern(string: site) { context.setPermissionStatus(.grantedExplicitly, for: pattern) } }
            try controller.load(context)
            running[one.id] = context
            troubles[one.id] = nil
            // Its own pages from the last time could not load before.
            for (_, tab) in pages(of: one) where tab.webView != nil { if let url = tab.url { tab.load(URLRequest(url: url)) } }
        } catch {
            Trail.add("extension did not start", error)
            troubles[one.id] = error.localizedDescription
        }
        showButtons()
    }

    func turnOn(_ id: String) async {
        change(id) { $0.isOn = true }
        if let one = known.first(where: { $0.id == id }) { await run(one) }
    }
    /// For one that hangs. What it has saved, its settings and its open pages stay.
    func restart(_ id: String, in window: NSWindow? = nil) async {
        guard let one = known.first(where: { $0.id == id }), one.isOn, restarting.insert(id).inserted else { return }
        if let old = running.removeValue(forKey: id) { try? controller.unload(old) }
        showButtons()
        await run(one)
        restarting.remove(id)
        showButtons()
        guard let trouble = troubles[id] else { return }
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (String(localized: "“\(one.name)” did not start again"), trouble)
        await alert.show(in: window)
    }
    /// When the profile is deleted.
    func stop() {
        starting?.cancel()
        for context in running.values { try? controller.unload(context) }
        running = [:]
    }

    /// The tabs that show a page of this extension itself.
    private func pages(of one: Known) -> [(BrowserWindow, Tab)] {
        windows().flatMap { window in window.tabs.filter { $0.url?.scheme == "webkit-extension" && $0.url?.host()?.lowercased() == one.base.uuidString.lowercased() }.map { (window, $0) } }
    }
    func turnOff(_ id: String) {
        if let one = known.first(where: { $0.id == id }) { for (window, tab) in pages(of: one) { window.close(tab) } }
        if let context = running.removeValue(forKey: id) { try? controller.unload(context) }
        troubles[id] = nil
        change(id) { $0.isOn = false }
    }
    /// Always the same size, because some extensions hand over larger pictures than they are asked for.
    func icon(_ one: Known, for tab: Tab?) -> NSImage? {
        guard let own = running[one.id]?.action(for: tab)?.icon(for: CGSize(width: 16, height: 16)), own.size.width > 0, let icon = own.copy() as? NSImage else {
            return NSImage(systemSymbolName: "\(one.name.prefix(1).lowercased()).square", accessibilityDescription: nil) ?? NSImage(systemSymbolName: "puzzlepiece", accessibilityDescription: nil)
        }
        let scale = 16 / max(own.size.width, own.size.height)
        icon.size = NSSize(width: own.size.width * scale, height: own.size.height * scale)
        return icon
    }
    func setInToolbar(_ id: String, _ isInToolbar: Bool) { change(id) { $0.isInToolbar = isInToolbar } }

    /// Forgets it and everything it has saved.
    func remove(_ id: String) async {
        if let context = running[id] {
            let types = WKWebExtensionController.allExtensionDataTypes
            if let record = await controller.dataRecord(ofTypes: types, for: context) { await controller.removeData(ofTypes: types, from: [record]) }
        }
        turnOff(id)
        known.removeAll { $0.id == id }
        save()
        showButtons()
    }

    /// Asks before a new one gets to see anything.
    func add(_ path: String, in window: NSWindow?) async {
        do {
            let new = try await Self.read(path)
            let name = new.displayName ?? URL(filePath: path).deletingPathExtension().lastPathComponent
            guard await ask(String(localized: "Turn on “\(name)”?"), Self.explain(new.requestedPermissions, new.allRequestedMatchPatterns), String(localized: "Turn On"), icon: new.icon(for: CGSize(width: 64, height: 64)), in: window) else { return }
            await add(path, name: name)
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "This extension can’t be used")
            alert.informativeText = error.localizedDescription
            await alert.show(in: window)
        }
    }
    func add(_ path: String, name: String) async {
        let id = Self.safariID(path) ?? path
        if known.contains(where: { $0.id == id }) { return await turnOn(id) }
        known.append(Known(id: id, path: path, base: UUID(), name: name))
        save()
        await turnOn(id)
    }

    static func explain(_ permissions: Set<WKWebExtension.Permission>, _ sites: Set<WKWebExtension.MatchPattern>) -> String {
        var lines: [String] = []
        if sites.contains(where: { $0.matchesAllHosts || $0.matchesAllURLs }) {
            lines.append(String(localized: "It can read and change every page you open, also what you type there, such as passwords."))
        } else if !sites.isEmpty {
            lines.append(String(localized: "It can read and change pages of: \(sites.compactMap(\.host).sorted().formatted(.list(type: .and)))"))
        }
        let words: [(WKWebExtension.Permission, String)] = [
            (.tabs, String(localized: "It can see the addresses and titles of your tabs.")), (.cookies, String(localized: "It can read cookies.")),
            (.clipboardWrite, String(localized: "It can write to the clipboard.")), (.nativeMessaging, String(localized: "It can talk to its app on this Mac.")),
        ]
        lines += words.filter { permissions.contains($0.0) }.map(\.1)
        return lines.isEmpty ? String(localized: "It asks for no access to your pages.") : lines.joined(separator: "\n")
    }

    // MARK: Finding

    struct Found: Identifiable { let id: String, path: String, name: String, icon: NSImage }

    /// Extensions made for Safari come inside an app.
    static func installed() -> [Found] {
        let files = FileManager.default
        let apps = files.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
            .flatMap { (try? files.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }.filter { $0.pathExtension == "app" }
        return apps.flatMap { app -> [Found] in
            let parts = (try? files.contentsOfDirectory(at: app.appending(path: "Contents/PlugIns"), includingPropertiesForKeys: nil)) ?? []
            return parts.compactMap { part in
                guard part.pathExtension == "appex", let kind = Updater.info(part)["NSExtension"] as? [String: Any],
                      kind["NSExtensionPointIdentifier"] as? String == "com.apple.Safari.web-extension", let id = safariID(part.path) else { return nil }
                return Found(id: id, path: part.path, name: files.displayName(atPath: app.path).replacing(".app", with: ""), icon: NSWorkspace.shared.icon(forFile: app.path))
            }
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private static func safariID(_ path: String) -> String? {
        guard path.hasSuffix(".appex"), let name = Updater.info(URL(filePath: path))["CFBundleIdentifier"] as? String else { return nil }
        var code: SecStaticCode?, details: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details) == errSecSuccess else { return name }
        return ((details as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String).map { "\(name) (\($0))" } ?? name
    }

    // MARK: Asking

    private func ask(_ title: String, _ text: String, _ yes: String, icon: NSImage?, in window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText, alert.icon) = (title, text, icon)
        alert.addButton(withTitle: yes)
        alert.addButton(withTitle: String(localized: "Cancel"))
        return await alert.show(in: window) == .alertFirstButtonReturn
    }
    private func name(_ context: WKWebExtensionContext) -> String { context.webExtension.displayName ?? String(localized: "Extension") }
    private func allow(_ context: WKWebExtensionContext, _ text: String) async -> Bool {
        await ask(String(localized: "Allow “\(name(context))” to do more?"), text, String(localized: "Allow"), icon: context.webExtension.icon(for: CGSize(width: 64, height: 64)), in: windows().first?.window)
    }
}

// MARK: - What extensions ask for

extension Extensions: WKWebExtensionControllerDelegate {
    func webExtensionController(_ c: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext) -> [any WKWebExtensionWindow] { windows() }
    func webExtensionController(_ c: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { windows().first }

    func webExtensionController(_ c: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration, for context: WKWebExtensionContext) async throws -> (any WKWebExtensionTab)? {
        guard let window = configuration.window as? BrowserWindow ?? windows().first ?? openWindow() else { return nil }
        guard let url = configuration.url else { window.newTab(nil); return window.selected }
        return window.open(URLRequest(url: url), from: configuration.parentTab as? Tab, select: configuration.shouldBeActive)
    }
    func webExtensionController(_ c: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration, for context: WKWebExtensionContext) async throws -> (any WKWebExtensionWindow)? {
        guard let window = openWindow() else { return nil }
        for (i, url) in configuration.tabURLs.enumerated() {
            if i == 0 { window.go(to: url) } else { window.open(URLRequest(url: url), from: nil, select: false) }
        }
        return window
    }
    func webExtensionController(_ c: WKWebExtensionController, openOptionsPageFor context: WKWebExtensionContext) async throws {
        if let url = context.optionsPageURL, let window = windows().first ?? openWindow() { window.open(URLRequest(url: url), from: nil, select: true) }
    }

    func webExtensionController(_ c: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>, in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext) async -> (Set<WKWebExtension.Permission>, Date?) {
        guard await allow(context, Self.explain(permissions, [])) else { return ([], nil) }
        change(context.uniqueIdentifier) { $0.permissions.formUnion(permissions.map(\.rawValue)) }
        return (permissions, nil)
    }
    func webExtensionController(_ c: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>, in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext) async -> (Set<URL>, Date?) {
        let hosts = Set(urls.compactMap { $0.host() }).sorted().formatted(.list(type: .and))
        return await allow(context, String(localized: "It can read and change pages of: \(hosts)")) ? (urls, nil) : ([], nil)
    }
    func webExtensionController(_ c: WKWebExtensionController, promptForPermissionMatchPatterns patterns: Set<WKWebExtension.MatchPattern>, in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext) async -> (Set<WKWebExtension.MatchPattern>, Date?) {
        guard await allow(context, Self.explain([], patterns)) else { return ([], nil) }
        change(context.uniqueIdentifier) { $0.sites.formUnion(patterns.map(\.string)) }
        return (patterns, nil)
    }

    // The buttons are changed in place: Proton Pass updates its button whenever its popup opens, and a popup whose button is replaced closes.
    func webExtensionController(_ c: WKWebExtensionController, didUpdate action: WKWebExtension.Action, forExtensionContext context: WKWebExtensionContext) { showButtons() }
    func webExtensionController(_ c: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action, for context: WKWebExtensionContext) async throws {
        guard let window = (action.associatedTab as? Tab)?.owner ?? windows().first else { return }
        action.popupWebView?.isInspectable = true
        let button = window.button(for: context.uniqueIdentifier), id = context.uniqueIdentifier
        if let popover = action.popupPopover {
            NotificationCenter.default.removeObserver(self, name: NSPopover.willCloseNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(popupCloses), name: NSPopover.willCloseNotification, object: popover)
            popup = (id, popover, nil)
        }
        action.popupPopover?.show(relativeTo: button.bounds, of: button, preferredEdge: button.isFlipped ? .maxY : .minY)
    }

    @objc private func popupCloses(_ notification: Notification) { popup?.closed = ProcessInfo.processInfo.systemUptime }
    /// Closes the popup of this extension. True if it was open when the mouse button went down, so the click is done with it.
    func closePopup(of id: String, since pressed: TimeInterval) -> Bool {
        guard let popup, popup.id == id else { return false }
        if let closed = popup.closed { return closed >= pressed - 0.05 }
        popup.popover?.performClose(nil)
        return true
    }

    /// Safari hands these to the extension's app. The few that Proton Pass needs are answered here. Its other messages,
    /// some with its login in them, are neither used nor kept.
    func webExtensionController(_ c: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier id: String?, for context: WKWebExtensionContext) async throws -> Any? {
        guard context.uniqueIdentifier.hasPrefix("me.proton.pass.") else { throw CocoaError(.featureUnsupported) }
        let object = (message as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? message as? [String: Any]
        guard let kind = object?.keys.first else { return nil }
        let content = object?[kind] as? [String: Any]
        switch kind {
        case "readFromClipboard": return NSPasteboard.general.string(forType: .string)
        case "writeToClipboard":
            guard let text = content?["Content"] as? String else { return nil }
            NSPasteboard.general.clearContents()
            // Clipboard managers leave alone what is marked like this.
            NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            NSPasteboard.general.setString(text, forType: .string)
            return nil
        case "fetchRelatedOrigins":
            // Which other sites may use a site's passkeys.
            guard let url = (content?["url"] as? String).flatMap(URL.init(string:)), url.scheme == "https", url.path == "/.well-known/webauthn",
                  let (data, reply) = try? await OpenProfile.web.data(from: url), let reply = reply as? HTTPURLResponse else { return nil }
            let answer: [String: Any] = ["status": reply.statusCode, "finalUrl": reply.url?.absoluteString ?? url.absoluteString, "body": String(decoding: data, as: UTF8.self)]
            return (try? JSONSerialization.data(withJSONObject: answer)).map { String(decoding: $0, as: UTF8.self) }
        default: return nil
        }
    }
    func webExtensionController(_ c: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort, for context: WKWebExtensionContext) async throws { throw CocoaError(.featureUnsupported) }
}

// MARK: - What extensions see

extension BrowserWindow: WKWebExtensionWindow {
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { selected }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        window.isMiniaturized ? .minimized : window.styleMask.contains(.fullScreen) ? .fullscreen : .normal
    }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { profile.id == nil }
    func frame(for context: WKWebExtensionContext) -> CGRect { window.frame }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { window.screen?.frame ?? .zero }
    func focus(for context: WKWebExtensionContext) async throws { if !Session.isCheck { window.makeKeyAndOrderFront(nil) } }
    func close(for context: WKWebExtensionContext) async throws { window.performClose(nil) }
}

extension Tab: WKWebExtensionTab {
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { owner }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { owner?.tabs.firstIndex(of: self) ?? NSNotFound }
    /// None while it sleeps.
    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func url(for context: WKWebExtensionContext) -> URL? { url }
    func title(for context: WKWebExtensionContext) -> String? { title }
    func isPinned(for context: WKWebExtensionContext) -> Bool { isPinned }
    func isSelected(for context: WKWebExtensionContext) -> Bool { owner?.selected === self }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !isLoading }
    func zoomFactor(for context: WKWebExtensionContext) -> Double { zoom }
    func isPlayingAudio(for context: WKWebExtensionContext) -> Bool { isHeard }
    func isMuted(for context: WKWebExtensionContext) -> Bool { isSilent }
    func setMuted(_ muted: Bool, for context: WKWebExtensionContext) async throws { owner?.mute(self, muted) }
    func setPinned(_ pinned: Bool, for context: WKWebExtensionContext) async throws { owner?.pin(self, pinned) }
    func setZoomFactor(_ zoomFactor: Double, for context: WKWebExtensionContext) async throws { zoom = zoomFactor }
    func loadURL(_ url: URL, for context: WKWebExtensionContext) async throws { load(URLRequest(url: url)); owner?.tabTurned(self) }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext) async throws { if fromOrigin { webView?.reloadFromOrigin() } else { reload() } }
    func goBack(for context: WKWebExtensionContext) async throws { goBack() }
    func goForward(for context: WKWebExtensionContext) async throws { webView?.goForward() }
    func activate(for context: WKWebExtensionContext) async throws { owner?.select(self) }
    func setSelected(_ selected: Bool, for context: WKWebExtensionContext) async throws { if selected { owner?.select(self) } }
    func close(for context: WKWebExtensionContext) async throws { owner?.close(self) }
}
