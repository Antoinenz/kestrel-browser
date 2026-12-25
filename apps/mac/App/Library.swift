import BrowserCore
import SwiftUI

/// The history or the bookmarks of a profile: to search, open and delete.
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
    @State private var chosen: Set<String> = []
    @State private var renamed: KeptPage?
    @State private var name = ""

    struct Day: Identifiable {
        let id: Date
        var pages: [KeptPage]
    }

    var body: some View {
        List(selection: $chosen) {
            ForEach(days) { day in
                if kind == .history {
                    Section(day.id.formatted(Self.dayStyle)) { rows(day.pages) }
                } else { rows(day.pages) }
            }
        }
        .contextMenu(forSelectionType: String.self) { urls in
            if !urls.isEmpty {
                Button("Open") { go(urls, inNewTab: false) }
                Button("Open in New Tab") { go(urls, inNewTab: true) }
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(urls.sorted().joined(separator: "\n"), forType: .string)
                }
                Divider()
                if kind == .bookmarks, urls.count == 1, let page = days.first?.pages.first(where: { urls.contains($0.url) }) {
                    Button("Rename…") { (renamed, name) = (page, page.title) }
                }
                Button("Delete", role: .destructive) { delete(urls) }
            }
        } primaryAction: { go($0, inNewTab: NSEvent.modifierFlags.contains(.command)) }
        .onDeleteCommand { delete(chosen) }
        .overlay {
            if days.isEmpty {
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
        .alert("Rename Bookmark", isPresented: Binding { renamed != nil } set: { if !$0 { renamed = nil } }) {
            TextField("Name", text: $name)
            Button("Rename") {
                if let renamed { profile.marks.saveBookmark(url: renamed.url, title: name) }
                changed()
                load()
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: text, initial: true) { load() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in load() }
    }

    private func rows(_ pages: [KeptPage]) -> some View {
        ForEach(pages, id: \.url) { page in
            HStack(spacing: 8) {
                Group {
                    if let icon = URL(string: page.url).flatMap(profile.icons.icon) { Image(nsImage: icon) } else { Image(systemName: "globe").foregroundStyle(.secondary) }
                }
                .frame(width: 16, height: 16)
                Text(page.title.isEmpty ? page.url : page.title).lineLimit(1)
                Text(URL(string: page.url)?.host() ?? "").foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
                Spacer()
                if kind == .history { Text(Self.date(page), format: .dateTime.hour().minute()).foregroundStyle(.secondary).monospacedDigit() }
            }
            .help(page.url)
        }
    }

    private static let dayStyle = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide).year()
    private static func date(_ page: KeptPage) -> Date { Date(timeIntervalSince1970: Double(page.time)) }

    private func load() {
        if kind == .bookmarks {
            let pages = profile.marks.bookmarks().reversed().filter { text.isEmpty || ($0.title + " " + $0.url).localizedStandardContains(text) }
            days = pages.isEmpty ? [] : [Day(id: .distantPast, pages: pages)]
        } else {
            days = profile.core.recentPages(text: text, limit: 2000).reduce(into: []) { days, page in
                let day = Calendar.current.startOfDay(for: Self.date(page))
                if days.last?.id == day { days[days.count - 1].pages.append(page) } else { days.append(Day(id: day, pages: [page])) }
            }
        }
    }
    private func go(_ urls: Set<String>, inNewTab: Bool) {
        for (i, url) in urls.sorted().compactMap(URL.init(string:)).enumerated() { open(url, inNewTab || i > 0) }
    }
    private func delete(_ urls: Set<String>) {
        for url in urls { if kind == .history { profile.core.forgetPage(url: url) } else { profile.marks.forgetBookmark(url: url) } }
        chosen = []
        if kind == .bookmarks { changed() }
        load()
    }
}
