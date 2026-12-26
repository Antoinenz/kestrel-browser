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
        } + [OtherBrowser(kind: .safari, name: "Safari", folder: library.path, app: "com.apple.Safari")]
    }

    /// What to bring over. Only Safari has the last two.
    struct Wanted { var bookmarks = true, history = true, tabs = true, cookies = true }

    /// Reads what is asked for and adds it. The windows and cookies are for the caller.
    @concurrent func bring(_ wanted: Wanted, into core: Core, icons: URL?) async throws -> Arrived {
        switch kind {
        case .file: return Arrived(try core.importBookmarksFile(path: folder))
        case .browser: return Arrived(try core.importProfile(folder: folder, bookmarks: wanted.bookmarks, pages: wanted.history))
        case .safari: return try Self.bring(wanted, from: URL(filePath: folder), into: core, icons: icons)
        }
    }

    private static func bring(_ wanted: Wanted, from library: URL, into core: Core, icons: URL?) throws -> Arrived {
        var new = Arrived()
        /// What cannot be read is left out and named. Only without permission is it no use to go on.
        func read<T>(_ part: Arrived.Part, _ get: () throws -> T) throws -> T? {
            do { return try get() } catch ImportError.NotAllowed { throw ImportError.NotAllowed(message: "") } catch {
                new.missed.append(part)
                return nil
            }
        }
        // Everything is read before anything is added.
        var marks = wanted.bookmarks ? try read(.bookmarks) { try safariBookmarks(library.appending(path: "Safari/Bookmarks.plist")) } ?? [] : []
        let groups = wanted.tabs ? try read(.tabs) { try safariTabs(library: library.path) } ?? [] : []
        new.cookies = wanted.cookies ? try read(.cookies) { try safariCookies(library: library.path) } ?? [] : []
        // There are no tab groups here yet.
        for group in groups where !group.name.isEmpty {
            let folder = Shelf.join(String(localized: "Tab Groups"), group.name.replacing("\n", with: " "))
            marks += group.tabs.map { KeptPage(url: $0.url, title: $0.title, time: 0, folder: folder) }
        }
        new.windows = groups.filter(\.name.isEmpty)
        if wanted.history, let pages = try read(.history, { try core.importProfile(folder: library.appending(path: "Safari").path, bookmarks: false, pages: true) }) { new.pages = Int(pages.pages) }
        // Safari does not say when they were added. This keeps their order.
        let start = Int64(Date.now.timeIntervalSince1970) - Int64(marks.count)
        for i in marks.indices { marks[i].time = start + Int64(i) }
        new.bookmarks = Int(core.importBookmarks(bookmarks: marks).bookmarks)
        // Not worth a word if it fails: the sites are asked for theirs then.
        if let icons, let found = try? safariIcons(library: library.path) { Icons.take(found, from: URL(filePath: safariIconFolder(library: library.path)), to: icons) }
        return new
    }

    private static func safariBookmarks(_ file: URL) throws -> [KeptPage] {
        let data: Data
        do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return [] } catch CocoaError.fileReadNoPermission { throw ImportError.NotAllowed(message: "") }
        var found: [KeptPage] = []
        func collect(_ node: [String: Any], _ folder: String) {
            if let url = node["URLString"] as? String {
                found.append(KeptPage(url: url, title: (node["URIDictionary"] as? [String: Any])?["title"] as? String ?? "", time: 0, folder: folder))
            }
            for child in node["Children"] as? [[String: Any]] ?? [] {
                // The favourites and the menu are no folders of the user.
                let name = switch child["Title"] as? String ?? "" {
                case "BookmarksBar", "BookmarksMenu": ""
                case "com.apple.ReadingList": String(localized: "Reading List")
                case let name: name.replacing("\n", with: " ")
                }
                collect(child, child["Children"] == nil || name.isEmpty ? folder : Shelf.join(folder, name))
            }
        }
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        collect(root, "")
        return found
    }
}

/// What is new here.
nonisolated struct Arrived: Sendable {
    enum Part { case bookmarks, history, tabs, cookies }
    var bookmarks = 0, pages = 0
    /// Safari's, still to be opened.
    var windows: [TabGroup] = []
    /// Still to be given to WebKit. Never to be written down or logged.
    var cookies: [SiteCookie] = []
    var missed: [Part] = []

    init() {}
    init(_ new: Imported) { (bookmarks, pages) = (Int(new.bookmarks), Int(new.pages)) }
}

extension OpenProfile {
    /// Signs in to sites as in the other browser. Returns how many sites there are.
    func take(_ cookies: [SiteCookie]) async -> Int {
        let all = cookies.compactMap { one -> HTTPCookie? in
            var about: [HTTPCookiePropertyKey: Any] = [
                .domain: one.domain, .path: one.path, .name: one.name, .value: one.value, .expires: Date(timeIntervalSince1970: Double(one.expires)),
            ]
            if one.secure { about[.secure] = "TRUE" }
            if one.httpOnly { about[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let same = one.sameSite { about[.sameSitePolicy] = same }
            return HTTPCookie(properties: about)
        }
        if #available(macOS 26, *) { await store.httpCookieStore.setCookies(all) } else {
            for one in all { await store.httpCookieStore.setCookie(one) }
        }
        // Without the subdomains, most of which nobody has heard of.
        return Set(all.map { $0.domain.split(separator: ".").suffix(2).joined(separator: ".") }).count
    }
}

/// Asks from where, what, and into which profile. Then says what has arrived.
struct ImportView: View {
    let session: Session
    @State var browsers: [OtherBrowser]
    @State private var chosen = ""
    @State private var profile: Int64?
    @State private var wanted = OtherBrowser.Wanted()
    @State private var state = Progress.asking

    private enum Progress { case asking, working, done([LocalizedStringKey], [LocalizedStringKey]), notAllowed, failed(String) }
    private var source: OtherBrowser? { browsers.first { $0.id == chosen } ?? browsers.first }
    private var target: Profile { session.profiles[profile] ?? session.current }
    private var isWorking: Bool { if case .working = state { true } else { false } }
    private var wantsNothing: Bool { !wanted.bookmarks && !wanted.history && (source?.kind != .safari || !wanted.tabs && !wanted.cookies) }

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
                        Toggle("Bookmarks", isOn: $wanted.bookmarks)
                        Toggle("History", isOn: $wanted.history)
                        if source?.kind == .safari {
                            Toggle("Open tabs and tab groups", isOn: $wanted.tabs)
                            Toggle("Cookies, to stay signed in to sites", isOn: $wanted.cookies)
                        }
                    }
                }
                if session.profiles.all.count > 1 {
                    Choices("Into profile:") {
                        Picker("Into profile:", selection: Binding { target.id } set: { profile = $0 }) {
                            ForEach(session.profiles.all, id: \.id) { one in Label { Text(one.name) } icon: { Image(nsImage: session.profiles.picture(one, 16)) }.tag(one.id) }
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
                    .disabled(isWorking || source == nil || source?.kind != .file && wantsNothing)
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
        case .done(let new, let missed):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(new.indices, id: \.self) { Label(new[$0], systemImage: "checkmark.circle.fill") }
                ForEach(missed.indices, id: \.self) { Label(missed[$0], systemImage: "exclamationmark.triangle.fill") }
            }
            .symbolRenderingMode(.multicolor)
        case .notAllowed:
            VStack(alignment: .leading, spacing: 8) {
                Text("macOS protects the data of Safari. Allow this app under Full Disk Access, open it again, and import once more. You can take the permission back afterwards.")
                Button("Open Full Disk Access…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
                }
            }
        case .failed(let reason): Text("That didn’t work: \(reason)")
        }
    }

    /// A line for each kind, first what has arrived and then what could not be read.
    private func lines(_ new: Arrived, tabs: Int, windows: Int, sites: Int) -> Progress {
        var good: [LocalizedStringKey] = []
        if new.bookmarks > 0 { good.append("^[\(new.bookmarks) bookmark](inflect: true)") }
        if new.pages > 0 { good.append("^[\(new.pages) page](inflect: true) of history") }
        if tabs > 0 { good.append("^[\(tabs) tab](inflect: true) in ^[\(windows) window](inflect: true)") }
        if sites > 0 { good.append("Cookies of ^[\(sites) site](inflect: true)") }
        if good.isEmpty, new.missed.isEmpty { good = ["Everything was here already."] }
        let missed = new.missed.map { part -> LocalizedStringKey in
            switch part {
            case .bookmarks: "The bookmarks could not be read."
            case .history: "The history could not be read."
            case .tabs: "The open tabs could not be read."
            case .cookies: "The cookies could not be brought over."
            }
        }
        return .done(good, missed)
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
        let info = target, profile = session.profile(info), wanted = wanted
        state = .working
        Task {
            do {
                var new = try await source.bring(wanted, into: profile.core, icons: profile.icons.folder)
                profile.icons.lookAgain()
                // First, so that the pages find them. But the tabs come, whatever WebKit does.
                var sites: Int?
                let cookies = new.cookies
                await within(.seconds(60)) { sites = await profile.take(cookies) }
                if sites == nil { new.missed.append(.cookies) }
                let open = session.open(new.windows, in: info)
                state = lines(new, tabs: open.tabs, windows: open.windows, sites: sites ?? 0)
                session.bookmarksChanged()
                if open.windows > 0, !Session.isCheck { AppDelegate.shared?.panels.window("Import")?.makeKeyAndOrderFront(nil) }
            } catch ImportError.NotAllowed { state = .notAllowed } catch { state = .failed(error.localizedDescription) }
        }
    }
}
