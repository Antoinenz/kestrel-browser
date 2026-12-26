import BrowserCore
import SwiftUI
import UniformTypeIdentifiers

/// A profile of another browser on this Mac, or a file it has saved its bookmarks to.
nonisolated struct OtherBrowser: Identifiable, Equatable, Sendable {
    enum Kind { case browser, safari, file }
    let kind: Kind, name: String
    var folder = ""
    /// Its bundle identifier.
    var app = ""
    var id: String { folder }

    /// Those that keep their things like Chrome or like Firefox, and where.
    private static let known = [
        ("Google Chrome", "com.google.Chrome", "Google/Chrome"), ("Helium", "net.imput.helium", "net.imput.helium"),
        ("Arc", "company.thebrowser.Browser", "Arc/User Data"), ("Brave", "com.brave.Browser", "BraveSoftware/Brave-Browser"),
        ("Microsoft Edge", "com.microsoft.edgemac", "Microsoft Edge"), ("Vivaldi", "com.vivaldi.Vivaldi", "Vivaldi"),
        ("Opera", "com.operasoftware.Opera", "com.operasoftware.Opera"), ("Chromium", "org.chromium.Chromium", "Chromium"),
        ("Firefox", "org.mozilla.firefox", "Firefox/Profiles"), ("Zen", "app.zen-browser.zen", "zen/Profiles"),
    ]
    /// Every Mac has Safari, so it is always there, but last, because it may not be allowed to read it.
    static func all(in library: URL) -> [OtherBrowser] {
        known.flatMap { name, app, path in
            let profiles = otherProfiles(root: library.appending(path: "Application Support/\(path)").path)
            return profiles.map { one in
                OtherBrowser(kind: .browser, name: profiles.count > 1 && !one.name.isEmpty ? "\(name) – \(one.name)" : name, folder: one.folder, app: app)
            }
        } + [OtherBrowser(kind: .safari, name: "Safari", folder: library.appending(path: "Safari").path, app: "com.apple.Safari")]
    }

    /// Reads what is asked for and adds it. Only what is new counts.
    @concurrent func bring(into core: Core, bookmarks: Bool, pages: Bool) async throws -> Imported {
        switch kind {
        case .file: return try core.importBookmarksFile(path: folder)
        case .browser: return try core.importProfile(folder: folder, bookmarks: bookmarks, pages: pages)
        case .safari:
            // First, so that nothing has been added yet if it fails.
            let marks = bookmarks ? try Self.safariBookmarks(URL(filePath: folder).appending(path: "Bookmarks.plist")) : []
            var new = try core.importProfile(folder: folder, bookmarks: false, pages: pages)
            new.bookmarks = core.importBookmarks(bookmarks: marks).bookmarks
            return new
        }
    }

    private static func safariBookmarks(_ file: URL) throws -> [KeptPage] {
        let data: Data
        do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return [] } catch CocoaError.fileReadNoPermission { throw ImportError.NotAllowed(message: "") }
        var found: [(String, String)] = []
        func collect(_ node: [String: Any]) {
            // The reading list is no bookmark folder.
            if node["Title"] as? String == "com.apple.ReadingList" { return }
            if let url = node["URLString"] as? String { found.append((url, (node["URIDictionary"] as? [String: Any])?["title"] as? String ?? "")) }
            for child in node["Children"] as? [[String: Any]] ?? [] { collect(child) }
        }
        collect(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:])
        // Safari does not say when they were added. This keeps their order.
        let start = Int64(Date.now.timeIntervalSince1970) - Int64(found.count)
        return found.enumerated().map { KeptPage(url: $1.0, title: $1.1, time: start + Int64($0)) }
    }
}

/// Asks from where, what, and into which profile. Then says what has arrived.
struct ImportView: View {
    let session: Session
    @State var browsers: [OtherBrowser]
    @State private var chosen = ""
    @State private var profile: Int64?
    @State private var bookmarks = true
    @State private var history = true
    @State private var state = Progress.asking

    private enum Progress { case asking, working, done(Imported), notAllowed, failed(String) }
    private var source: OtherBrowser? { browsers.first { $0.id == chosen } ?? browsers.first }
    private var target: Profile { session.profiles[profile] ?? session.current }
    private var isWorking: Bool { if case .working = state { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Page {
                Choices("Import from:") {
                    Picker("Import from:", selection: Binding { source?.id ?? "" } set: { if $0 == "file" { choose() } else { (chosen, state) = ($0, .asking) } }) {
                        ForEach(browsers) { one in Label { Text(one.name) } icon: { icon(one) }.tag(one.id) }
                        Divider()
                        Text("Bookmarks File…").tag("file")
                    }
                    .labelsHidden().fixedSize()
                }
                if source?.kind != .file {
                    Choices("Bring over:") {
                        Toggle("Bookmarks", isOn: $bookmarks)
                        Toggle("History", isOn: $history)
                    }
                }
                if session.profiles.all.count > 1 {
                    Choices("Into profile:") {
                        Picker("Into profile:", selection: Binding { target.id } set: { profile = $0 }) {
                            ForEach(session.profiles.all, id: \.id) { one in Label { Text(one.name) } icon: { Image(nsImage: one.picture(16)) }.tag(one.id) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            }
            HStack(alignment: .bottom) {
                message.font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 16)
                Button("Import") { bring() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || source == nil || source?.kind != .file && !bookmarks && !history)
            }
        }
        .disabled(isWorking)
        .padding(.horizontal, 36).padding(.vertical, 24)
        .frame(width: 520)
    }

    @ViewBuilder private var message: some View {
        switch state {
        case .asking: Text("Nothing changes in the other browser. Passwords stay there, too.").foregroundStyle(.secondary)
        case .working: ProgressView().controlSize(.small)
        case .done(let new):
            Label(arrived(Int(new.bookmarks), Int(new.pages)), systemImage: "checkmark.circle.fill").symbolRenderingMode(.multicolor)
        case .notAllowed:
            VStack(alignment: .leading, spacing: 8) {
                Text("macOS protects the data of Safari. Allow this app under Full Disk Access and open it again. Or save your bookmarks in Safari with File > Export, and choose that file here.")
                Button("Open Full Disk Access…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
                }
            }
        case .failed(let reason): Text("That didn’t work: \(reason)")
        }
    }

    private func arrived(_ marks: Int, _ pages: Int) -> LocalizedStringKey {
        switch (marks > 0, pages > 0) {
        case (true, true): "Added ^[\(marks) bookmark](inflect: true) and ^[\(pages) page](inflect: true) of history."
        case (true, false): "Added ^[\(marks) bookmark](inflect: true)."
        case (false, true): "Added ^[\(pages) page](inflect: true) of history."
        case (false, false): "Everything was here already."
        }
    }

    private func icon(_ one: OtherBrowser) -> Image {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: one.app) else { return Image(systemName: one.kind == .file ? "doc" : "globe") }
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = NSSize(width: 16, height: 16)
        return Image(nsImage: icon)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.message = String(localized: "Choose the file that the other browser saved its bookmarks to.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        browsers.removeAll { $0.kind == .file }
        browsers.append(OtherBrowser(kind: .file, name: url.lastPathComponent, folder: url.path))
        (chosen, state) = (url.path, .asking)
    }

    private func bring() {
        guard let source else { return }
        // The one that is open, or what is suggested in its address field would not know of it.
        let core = session.profile(target).core
        state = .working
        Task {
            do {
                state = .done(try await source.bring(into: core, bookmarks: bookmarks, pages: history))
                session.bookmarksChanged()
            } catch ImportError.NotAllowed { state = .notAllowed } catch { state = .failed(error.localizedDescription) }
        }
    }
}
