import BrowserCore
import SwiftUI

/// The history or the bookmarks of a profile: to search, open, sort into folders and delete.
struct LibraryView: View {
    enum Kind { case history, bookmarks }
    let kind: Kind
    let profile: OpenProfile
    /// The address, and whether it goes in a new tab.
    let open: (URL, Bool) -> Void
    /// Bookmarks were changed here.
    let changed: () -> Void

    @State private var text = ""
    @State private var days: [Day] = []
    @State private var tree: [Entry] = []
    @State private var chosen: Set<String> = []
    @State private var asked: Question?
    @State private var name = ""

    struct Day: Identifiable {
        let id: Date
        var entries: [Entry]
    }
    /// A page, or a folder with what is in it.
    struct Entry: Identifiable {
        let id: String
        var page: KeptPage?
        var folder = ""
        var children: [Entry]?
        /// The page itself, or all in the folder.
        var pages: [KeptPage] { page.map { [$0] } ?? children?.flatMap(\.pages) ?? [] }

        init(_ page: KeptPage) { (id, self.page) = (page.folder + "\n\n" + page.url, page) }
        init(_ shelf: Shelf) {
            (id, folder) = (shelf.path, shelf.path)
            children = Self.all(in: shelf)
        }
        static func all(in shelf: Shelf) -> [Entry] { shelf.folders.map(Entry.init) + shelf.pages.map(Entry.init) }
    }
    /// What the window asks before it does something.
    private enum Question {
        case name(Entry), folder([Entry]), delete([Entry])
        var title: LocalizedStringKey {
            switch self {
            case .name(let entry): entry.page == nil ? "Rename Folder" : "Rename Bookmark"
            case .folder: "New Folder"
            case .delete(let entries): "Delete ^[\(entries.flatMap(\.pages).count) bookmark](inflect: true)?"
            }
        }
    }

    var body: some View {
        Group {
            if kind == .history {
                List(selection: $chosen) {
                    ForEach(days) { day in Section(day.id.formatted(Self.dayStyle)) { ForEach(day.entries, content: row) } }
                }
            } else { List(tree, children: \.children, selection: $chosen, rowContent: row) }
        }
        .contextMenu(forSelectionType: String.self) { ids in menu(entries(ids)) } primaryAction: { ids in
            go(entries(ids).compactMap(\.page), inNewTab: NSEvent.modifierFlags.contains(.command))
        }
        .onDeleteCommand { delete(entries(chosen)) }
        .overlay {
            if days.isEmpty, tree.isEmpty {
                if !text.isEmpty { ContentUnavailableView.search(text: text) } else if kind == .history {
                    ContentUnavailableView("No history yet", systemImage: "clock")
                } else {
                    ContentUnavailableView("No bookmarks yet", systemImage: "star", description: Text("The star in the address field adds the page you are on."))
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            TextField("Search", text: $text)
                .textFieldStyle(.roundedBorder)
                .padding(10)
                .background(.bar)
        }
        .alert(asked?.title ?? "", isPresented: Binding { asked != nil } set: { if !$0 { asked = nil } }, presenting: asked) { question in
            switch question {
            case .name(let entry):
                TextField("Name", text: $name)
                Button("Rename") { rename(entry) }
            case .folder(let entries):
                TextField("Name", text: $name)
                Button("Move") { if !name.isEmpty { move(entries, to: name) } }
            case .delete(let entries):
                Button("Delete", role: .destructive) { deleteNow(entries) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: text, initial: true) { load() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in load() }
    }

    @ViewBuilder private func menu(_ entries: [Entry]) -> some View {
        let pages = entries.flatMap(\.pages)
        if !pages.isEmpty {
            if entries.count == 1, entries[0].page != nil { Button("Open") { go(pages, inNewTab: false) } }
            Button(pages.count > 1 ? "Open All in New Tabs" : "Open in New Tab") { go(pages, inNewTab: true) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(pages.map(\.url).joined(separator: "\n"), forType: .string)
            }
            Divider()
            if kind == .bookmarks {
                if entries.count == 1 { Button("Rename…") { (name, asked) = (entries[0].page?.title ?? Shelf.names(entries[0].folder).last ?? "", .name(entries[0])) } }
                Menu("Move to") {
                    Button("No Folder") { move(entries, to: "") }
                    ForEach(folders, id: \.self) { path in Button(Shelf.names(path).joined(separator: " › ")) { move(entries, to: path) } }
                    Divider()
                    Button("New Folder…") { (name, asked) = ("", .folder(entries)) }
                }
                Divider()
            }
            Button("Delete", role: .destructive) { delete(entries) }
        }
    }

    @ViewBuilder private func row(_ entry: Entry) -> some View {
        HStack(spacing: 8) {
            if let page = entry.page {
                Group {
                    if let icon = URL(string: page.url).flatMap(profile.icons.icon) { Image(nsImage: icon) } else { Image(systemName: "globe").foregroundStyle(.secondary) }
                }
                .frame(width: 16, height: 16)
                Text(page.title.isEmpty ? page.url : page.title).lineLimit(1)
                Text(URL(string: page.url)?.host() ?? "").foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
                Spacer()
                if kind == .history { Text(Self.date(page), format: .dateTime.hour().minute()).foregroundStyle(.secondary).monospacedDigit() }
                // Found by searching, it is not seen in its folder.
                if !text.isEmpty, !page.folder.isEmpty { Text(Shelf.names(page.folder).joined(separator: " › ")).foregroundStyle(.secondary).lineLimit(1) }
            } else {
                Image(systemName: "folder").foregroundStyle(.secondary).frame(width: 16, height: 16)
                Text(Shelf.names(entry.folder).last ?? "").lineLimit(1)
                Spacer()
                Text(entry.pages.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .help(entry.page?.url ?? "")
    }

    private static let dayStyle = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide).year()
    private static func date(_ page: KeptPage) -> Date { Date(timeIntervalSince1970: Double(page.time)) }

    private func load() {
        if kind == .bookmarks {
            let all = profile.marks.bookmarks()
            tree = text.isEmpty ? Entry.all(in: Shelf(all)) : all.filter { ($0.title + " " + $0.url).localizedStandardContains(text) }.map(Entry.init)
        } else {
            days = profile.core.recentPages(text: text, limit: 2000).reduce(into: []) { days, page in
                let day = Calendar.current.startOfDay(for: Self.date(page))
                if days.last?.id == day { days[days.count - 1].entries.append(Entry(page)) } else { days.append(Day(id: day, entries: [Entry(page)])) }
            }
        }
    }
    /// The ones with these names, in the order they are shown. Not those in a folder that is among them itself.
    private func entries(_ ids: Set<String>) -> [Entry] {
        func find(_ list: [Entry]) -> [Entry] { list.flatMap { ids.contains($0.id) ? [$0] : find($0.children ?? []) } }
        return find(tree + days.flatMap(\.entries))
    }
    /// All there are, each after the one it is in.
    private var folders: [String] {
        func paths(_ shelf: Shelf) -> [String] { shelf.folders.flatMap { [$0.path] + paths($0) } }
        return paths(Shelf(profile.marks.bookmarks()))
    }

    private func go(_ pages: [KeptPage], inNewTab: Bool) {
        for (i, url) in pages.compactMap({ URL(string: $0.url) }).enumerated() { open(url, inNewTab || i > 0) }
    }
    private func rename(_ entry: Entry) {
        if let page = entry.page { profile.marks.changeBookmark(page: page, title: name, folder: page.folder) } else if !name.isEmpty {
            put(entry, in: Shelf.join(Shelf.parent(entry.folder), name.replacing("\n", with: " ")))
        }
        finish()
    }
    private func move(_ entries: [Entry], to path: String) {
        for entry in entries {
            if let page = entry.page { profile.marks.changeBookmark(page: page, title: page.title, folder: path) } else if path != entry.folder, !path.hasPrefix(entry.folder + "\n") {
                put(entry, in: Shelf.join(path, Shelf.names(entry.folder).last ?? ""))
            }
        }
        finish()
    }
    /// Gives the folder another path, and everything in it, too.
    private func put(_ folder: Entry, in path: String) {
        for page in folder.pages { profile.marks.changeBookmark(page: page, title: page.title, folder: path + page.folder.dropFirst(folder.folder.count)) }
    }
    private func delete(_ entries: [Entry]) {
        // A whole folder is gone faster than one would like.
        if kind == .bookmarks, entries.contains(where: { $0.page == nil }) { asked = .delete(entries) } else { deleteNow(entries) }
    }
    private func deleteNow(_ entries: [Entry]) {
        for page in entries.flatMap(\.pages) {
            if kind == .history { profile.core.forgetPage(url: page.url) } else { profile.marks.forgetBookmark(url: page.url, folder: page.folder) }
        }
        finish()
    }
    private func finish() {
        chosen = []
        if kind == .bookmarks { changed() }
        load()
    }
}
