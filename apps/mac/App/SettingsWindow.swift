import BrowserCore
import SwiftUI

/// The settings: a row of icons, and one short page for each. The window takes the size of the page.
final class SettingsWindow: NSTabViewController {
    enum Page: String { case general, appearance, search, privacy, profiles, sync, extensions, updates }

    init(session: Session, updater: Updater?) {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        // The window animates its size, and pages that fade at the same time look restless.
        transitionOptions = []
        add(.general, String(localized: "General"), "gearshape", GeneralPage())
        add(.appearance, String(localized: "Appearance"), "paintbrush", AppearancePage(session: session))
        add(.search, String(localized: "Search"), "magnifyingglass", SearchPage(session: session))
        add(.privacy, String(localized: "Privacy"), "hand.raised", PrivacyPage(session: session))
        add(.profiles, String(localized: "Profiles"), "person.crop.circle", ProfilesPage(session: session))
        if Self.hasSync { add(.sync, String(localized: "Sync"), "cloud", SyncPage(syncer: session.syncer)) }
        add(.extensions, String(localized: "Extensions"), "puzzlepiece.extension", ExtensionsPage(session: session))
        if let updater { add(.updates, String(localized: "Updates"), "arrow.triangle.2.circlepath", UpdatesPage(updater: updater)) }
        show(Page(rawValue: UserDefaults.standard.string(forKey: "settingsPage") ?? "") ?? .general)
    }
    /// Not for everybody yet, see SYNC in Name.xcconfig.
    static var hasSync: Bool { Bundle.main.object(forInfoDictionaryKey: "Sync") as? String == "YES" }
    required init?(coder: NSCoder) { fatalError() }

    private func add(_ page: Page, _ title: String, _ symbol: String, _ view: some View) {
        let host = NSHostingController(rootView: view.padding(.horizontal, 36).padding(.vertical, 24).frame(width: 600).fixedSize())
        host.sizingOptions = .preferredContentSize
        host.title = title
        let item = NSTabViewItem(viewController: host)
        (item.identifier, item.label, item.image) = (page.rawValue, title, NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
        addTabViewItem(item)
    }
    func show(_ page: Page) {
        if let i = tabViewItems.firstIndex(where: { $0.identifier as? String == page.rawValue }) { selectedTabViewItemIndex = i }
    }
    func window() -> NSWindow {
        let window = NSWindow(contentViewController: self)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        fit(window, animate: false)
        return window
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        if !Session.isCheck, let page = item?.identifier as? String { UserDefaults.standard.set(page, forKey: "settingsPage") }
        if let window = view.window { fit(window, animate: window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) }
    }
    /// The page has changed its size by itself.
    override func preferredContentSizeDidChange(for viewController: NSViewController) {
        if let window = view.window, viewController === tabView.selectedTabViewItem?.viewController { fit(window, animate: false) }
    }
    /// The top edge stays where it is.
    private func fit(_ window: NSWindow, animate: Bool) {
        guard let page = tabView.selectedTabViewItem?.viewController else { return }
        page.view.layoutSubtreeIfNeeded()
        let size = page.view.fittingSize
        guard size.height > 0 else { return }
        window.title = page.title ?? ""
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.midX - frame.width / 2, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true, animate: animate)
    }
}

// MARK: - Pages

/// What a choice means, in small print below it.
struct Note: View {
    let text: Text
    init(_ text: LocalizedStringKey) { self.text = Text(text) }
    /// Exactly as it is, also if there is an address in it.
    init(plain text: String) { self.text = Text(verbatim: text) }
    var body: some View { text.font(.callout).foregroundStyle(.secondary).frame(maxWidth: 330, alignment: .leading).fixedSize(horizontal: false, vertical: true) }
}
/// A name on the left, and on the right what can be chosen.
struct Choices<Content: View>: View {
    let name: LocalizedStringKey
    @ViewBuilder let content: Content
    init(_ name: LocalizedStringKey, @ViewBuilder _ content: () -> Content) { (self.name, self.content) = (name, content()) }
    var body: some View {
        GridRow {
            // As wide on every page, so that nothing jumps from one to the next.
            Text(name).multilineTextAlignment(.trailing).frame(width: 160, alignment: .trailing).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain).accessibilityLabel(Text(name))
        }
    }
}
struct Page<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 16) { content }.toggleStyle(.checkbox) }
}

private struct GeneralPage: View {
    @AppStorage("restoresTabs") private var restoresTabs = true
    @AppStorage("holdsToQuit") private var holdsToQuit = true
    @AppStorage("downloads") private var downloads = ""
    @State private var isDefault = AppDelegate.isDefaultBrowser

    var body: some View {
        Page {
            Choices("Default browser:") {
                if isDefault { Text("Links from other apps open here") } else { Button("Make Default…") { AppDelegate.shared?.makeDefault(nil) } }
            }
            Choices("Other browsers:") { Button("Import Bookmarks and History…") { AppDelegate.shared?.showImport(nil) } }
            Divider()
            Choices("When it opens:") { Toggle("Bring back the windows and tabs from last time", isOn: $restoresTabs) }
            Choices("When it quits:") {
                Toggle("Hold ⌘Q to quit", isOn: $holdsToQuit)
                Note("So that nothing closes when you meant ⌘W.").padding(.leading, 20)
            }
            Divider()
            Choices("Save downloads in:") {
                Picker("Save downloads in:", selection: Binding { false } set: { if $0 { choose() } }) {
                    Label { Text(FileManager.default.displayName(atPath: Settings.downloads.path)) } icon: { Image(nsImage: icon) }.tag(false)
                    Divider()
                    Text("Other…").tag(true)
                }
                .labelsHidden().fixedSize()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in isDefault = AppDelegate.isDefaultBrowser }
    }
    private var icon: NSImage {
        let icon = NSWorkspace.shared.icon(forFile: Settings.downloads.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
    private func choose() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        panel.directoryURL = Settings.downloads
        if panel.runModal() == .OK, let url = panel.url { downloads = url.path }
    }
}

private struct AppearancePage: View {
    let session: Session
    @AppStorage("look") private var look = Settings.Look.system
    @AppStorage("tabsAtSide") private var tabsAtSide = false
    @AppStorage("showsSites") private var showsSites = true
    @AppStorage("showsWholeAddress") private var showsWholeAddress = false
    @AppStorage("showsStar") private var showsStar = true
    @AppStorage("showsExtensions") private var showsExtensions = true
    @AppStorage("showsProfile") private var showsProfile = true
    @AppStorage("showsLinks") private var showsLinks = true
    @AppStorage("showsOutline") private var showsOutline = true

    var body: some View {
        Page {
            Choices("Look:") {
                Picker("Look:", selection: $look) {
                    Text("Like macOS").tag(Settings.Look.system)
                    Divider()
                    Text("Light").tag(Settings.Look.light)
                    Text("Dark").tag(Settings.Look.dark)
                }
                .labelsHidden().fixedSize()
            }
            Choices("Tabs:") {
                Picker("Tabs:", selection: $tabsAtSide) {
                    Text("At the top").tag(false)
                    Text("At the side").tag(true)
                }
                .labelsHidden().fixedSize()
            }
            Choices("New tabs:") { Toggle("Show frequently visited sites and bookmarks", isOn: $showsSites) }
            Divider()
            Choices("Address:") {
                Toggle("Always show full addresses", isOn: $showsWholeAddress)
                Note("Otherwise they are short until you click into them.").padding(.leading, 20)
            }
            Divider()
            Choices("Page:") {
                Toggle("Show where a link leads when pointing at it", isOn: $showsLinks)
                Toggle("Draw a thin line around the page", isOn: $showsOutline)
            }
            Divider()
            Choices("Show in the toolbar:") {
                Toggle("Bookmark star", isOn: $showsStar)
                Toggle("Extensions", isOn: $showsExtensions)
                Toggle("Profile", isOn: $showsProfile)
            }
        }
        .onChange(of: [tabsAtSide, showsSites, showsWholeAddress, showsStar, showsExtensions, showsProfile, showsLinks, showsOutline]) { session.followSettings() }
        .onChange(of: look) { Settings.dress() }
    }
}

private struct SearchPage: View {
    let session: Session
    @AppStorage("searchEngine") private var engine = "duckduckgo"
    @AppStorage("searchAddress") private var address = ""
    @AppStorage("suggestionsAddress") private var suggestions = ""
    @AppStorage("suggestsSearches") private var suggestsSearches = true
    @AppStorage("suggestsHistory") private var suggestsHistory = true

    var body: some View {
        Page {
            Choices("Search engine:") {
                Picker("Search engine:", selection: $engine) {
                    ForEach(searchEngines(), id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                    Divider()
                    Text("Another…").tag("custom")
                }
                .labelsHidden().fixedSize()
                if engine == "custom" { own }
                Note("Start with a bang to search somewhere else, such as **!w** for Wikipedia.")
            }
            Divider()
            Choices("While typing, suggest:") {
                Toggle("Searches", isOn: $suggestsSearches)
                Note("For these, what you type in the address field is sent to the search engine. Never in a private window.").padding(.leading, 20)
                Toggle("Pages from the history and bookmarks", isOn: $suggestsHistory)
            }
        }
        .onChange(of: [engine, address, suggestions]) {
            Settings.chooseEngine()
            session.followSettings()
        }
    }

    @ViewBuilder private var own: some View {
        TextField("Address for searches", text: $address, prompt: Text(verbatim: "https://example.com/search?q=%s")).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 330)
        TextField("Address for suggestions", text: $suggestions, prompt: Text("For suggestions, if it has any")).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 330)
        Note(plain: canSearchWith(results: address) ? String(localized: "Put %s where the words go.")
            : String(localized: "Put %s where the words go, as in https://example.com/search?q=%s. Until then DuckDuckGo is used."))
    }
}

private struct PrivacyPage: View {
    let session: Session

    var body: some View {
        Page {
            Choices("Browsing data:") {
                Button("Delete Browsing Data…") { session.front?.deleteData(nil) }
                Note("The history, cookies and saved files, from the last hour or from all time.")
            }
            Divider()
            Choices("Private windows:") {
                Button("New Private Window") { AppDelegate.shared?.newPrivateWindow(nil) }
                Note("They keep no history and no cookies, and don’t use extensions.")
            }
        }
    }
}

private struct UpdatesPage: View {
    let updater: Updater
    @AppStorage("updatesAutomatically") private var updatesAutomatically = true

    var body: some View {
        Page {
            Choices("Version:") {
                Text(AppDelegate.version)
                if updater.ready == nil { Button("Check Now") { AppDelegate.shared?.checkForUpdates(nil) } } else { Button("Relaunch to Update") { AppDelegate.shared?.relaunchToUpdate(nil) } }
            }
            Divider()
            Choices("Updates:") {
                Toggle("Install automatically", isOn: $updatesAutomatically)
                Note("A new version is downloaded in the background and installed when you quit.").padding(.leading, 20)
            }
        }
    }
}

/// The app's other windows. One of each kind, made when it is asked for and gone when it is closed.
final class Panels: NSObject, NSWindowDelegate {
    private var open: [String: NSWindow] = [:]

    func show(_ name: String, _ title: String, size: NSSize, _ view: some View) {
        show(name) {
            let new = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
            new.contentMinSize = NSSize(width: 420, height: 300)
            new.contentView = NSHostingView(rootView: view)
            new.setContentSize(size)
            new.title = title
            return new
        }
    }
    func show(_ name: String, _ make: () -> NSWindow) {
        let window = open[name] ?? {
            let new = make()
            new.isReleasedWhenClosed = false
            new.tabbingMode = .disallowed
            if !new.setFrameUsingName(name) { new.center() }
            new.setFrameAutosaveName(name)
            new.delegate = self
            open[name] = new
            return new
        }()
        if Session.isCheck { window.orderBack(nil) } else { window.makeKeyAndOrderFront(nil) }
    }
    func window(_ name: String) -> NSWindow? { open[name] }
    func close(_ name: String) { open[name]?.close() }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        open = open.filter { $0.value !== window }
        // Its views would live on with it.
        window.contentViewController = nil
        window.contentView = nil
    }
}
