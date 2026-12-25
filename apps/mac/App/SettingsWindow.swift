import SwiftUI

/// Everything on one page, so nothing has to be looked for behind tabs.
struct SettingsView: View {
    let session: Session
    let updater: Updater?

    @AppStorage("restoresTabs") private var restoresTabs = true
    @AppStorage("updatesAutomatically") private var updatesAutomatically = true
    @AppStorage("suggestsSearches") private var suggestsSearches = true
    @AppStorage("suggestsHistory") private var suggestsHistory = true
    @AppStorage("showsWholeAddress") private var showsWholeAddress = false
    @AppStorage("showsStar") private var showsStar = true
    @AppStorage("showsExtensions") private var showsExtensions = true
    @AppStorage("showsProfile") private var showsProfile = true
    @AppStorage("look") private var look = Settings.Look.system
    @AppStorage("downloads") private var downloads = ""
    @State private var isDefault = AppDelegate.isDefaultBrowser

    var body: some View {
        Form {
            Section("General") {
                LabeledContent("Default browser") {
                    if isDefault { Text("Links from other apps open here") } else { Button("Make Default…") { AppDelegate.shared?.makeDefault(nil) } }
                }
                Toggle("Open the windows and tabs from last time", isOn: $restoresTabs)
                LabeledContent("Downloads go to") {
                    Button(FileManager.default.displayName(atPath: Settings.downloads.path)) { chooseDownloads() }
                }
            }
            Section("Appearance") {
                Picker("Look", selection: $look) {
                    Text("Like macOS").tag(Settings.Look.system)
                    Text("Light").tag(Settings.Look.light)
                    Text("Dark").tag(Settings.Look.dark)
                }
                Toggle("Show the whole address, not only the site", isOn: $showsWholeAddress)
            }
            Section("Toolbar") {
                Toggle("Bookmark star", isOn: $showsStar)
                Toggle("Extensions", isOn: $showsExtensions)
                Toggle("Profile", isOn: $showsProfile)
            }
            Section {
                Toggle("Suggest searches while typing", isOn: $suggestsSearches)
                Toggle("Suggest pages from the history and bookmarks", isOn: $suggestsHistory)
            } header: { Text("Search") } footer: { note("For searches, what you type in the address field is sent to DuckDuckGo. Never in a private window.") }
            Section("Privacy") {
                LabeledContent("History, cookies and saved files") { Button("Delete Browsing Data…") { session.front?.deleteData(nil) } }
            }
            if let updater {
                Section {
                    Toggle("Update automatically", isOn: $updatesAutomatically)
                    LabeledContent(AppDelegate.version) {
                        if updater.ready == nil { Button("Check Now") { AppDelegate.shared?.checkForUpdates(nil) } } else { Button("Relaunch to Update") { AppDelegate.shared?.relaunchToUpdate(nil) } }
                    }
                } header: { Text("Updates") }
            }
        }
        .formStyle(.grouped)
        .onChange(of: [showsWholeAddress, showsStar, showsExtensions, showsProfile]) { session.followSettings() }
        .onChange(of: look) { Settings.dress() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in isDefault = AppDelegate.isDefaultBrowser }
    }

    private func note(_ text: LocalizedStringKey) -> some View { Text(text).font(.callout).foregroundStyle(.secondary) }
    private func chooseDownloads() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        panel.directoryURL = Settings.downloads
        if panel.runModal() == .OK, let url = panel.url { downloads = url.path }
    }
}

/// The app's other windows. One of each kind, made when it is asked for and gone when it is closed.
final class Panels: NSObject, NSWindowDelegate {
    private var open: [String: NSWindow] = [:]

    func show(_ name: String, _ title: String, size: NSSize, _ view: some View) {
        let window = open[name] ?? {
            let new = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
            new.isReleasedWhenClosed = false
            new.tabbingMode = .disallowed
            new.contentMinSize = NSSize(width: 420, height: 300)
            new.contentView = NSHostingView(rootView: view)
            new.setContentSize(size)
            if !new.setFrameUsingName(name) { new.center() }
            new.setFrameAutosaveName(name)
            new.delegate = self
            open[name] = new
            return new
        }()
        window.title = title
        if Session.isCheck { window.orderBack(nil) } else { window.makeKeyAndOrderFront(nil) }
    }
    func window(_ name: String) -> NSWindow? { open[name] }
    func close(_ name: String) { open[name]?.close() }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        open = open.filter { $0.value !== window }
        // Its views would live on with it.
        window.contentView = nil
    }
}
