import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Which extensions a profile uses. A page of the settings.
struct ExtensionsPage: View {
    let session: Session
    @State private var chosen: Int64?

    var body: some View {
        let info = session.profiles[chosen] ?? session.current
        VStack(alignment: .leading, spacing: 14) {
            if session.profiles.all.count > 1 {
                Picker("Extensions of:", selection: Binding { info.id } set: { chosen = $0 }) {
                    ForEach(session.profiles.all, id: \.id) { one in Label { Text(one.name) } icon: { Image(nsImage: session.profiles.picture(one, 16)) }.tag(one.id) }
                }
                .fixedSize()
            }
            if let extensions = session.profile(info).extensions { ExtensionsList(extensions: extensions).id(info.id) }
        }
        // It stays with this one when another window comes to the front.
        .onAppear { chosen = chosen ?? session.current.id }
    }
}

private struct ExtensionsList: View {
    /// One that is installed, on or not.
    private struct Row: Identifiable { let id: String, path: String, name: String, icon: NSImage?, known: Extensions.Known? }

    let extensions: Extensions
    @State private var found: [Extensions.Found] = []
    @State private var selected: String?
    @State private var detail: WKWebExtension?
    @State private var isAdding = false

    private var rows: [Row] {
        let known = extensions.known.map { one in Row(id: one.id, path: one.path, name: one.name, icon: found.first { $0.id == one.id }?.icon, known: one) }
        let others = found.filter { one in !known.contains { $0.id == one.id } }.map { Row(id: $0.id, path: $0.path, name: $0.name, icon: $0.icon, known: nil) }
        return (known + others).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                List(rows, selection: $selected) { row in
                    HStack(spacing: 8) {
                        Toggle(row.name, isOn: Binding { row.known?.isOn == true } set: { turn(row, $0) }).labelsHidden()
                        icon(row.icon, 20)
                        Text(row.name).lineLimit(1)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.bordered)
                .frame(width: 214)
                Group {
                    if let row = rows.first(where: { $0.id == selected }) { about(row) } else {
                        Text(rows.isEmpty ? "No extensions on this Mac yet" : "Choose an extension to see what it does").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(height: 270)
            Text("Extensions made for Safari work here. Private windows don’t use them.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("More in the App Store…") { NSWorkspace.shared.open(URL(string: "macappstore://apps.apple.com/story/id1377753262")!) }
                Button("Add from a Folder or ZIP…") { isAdding = true }
            }
        }
        .toggleStyle(.checkbox)
        .fileImporter(isPresented: $isAdding, allowedContentTypes: [.folder, .zip]) { result in
            if case .success(let url) = result { Task { await extensions.add(url.path, in: window) } }
        }
        .onAppear {
            found = Extensions.installed()
            selected = selected ?? rows.first?.id
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in found = Extensions.installed() }
        .task(id: selected) {
            detail = nil
            if let row = rows.first(where: { $0.id == selected }) { detail = try? await Extensions.read(row.path) }
        }
    }

    private var window: NSWindow? { AppDelegate.shared?.panels.window("Settings") }
    private func turn(_ row: Row, _ isOn: Bool) {
        if !isOn { return extensions.turnOff(row.id) }
        Task { if row.known == nil { await extensions.add(row.path, in: window) } else { await extensions.turnOn(row.id) } }
    }

    @ViewBuilder private func icon(_ image: NSImage?, _ size: CGFloat) -> some View {
        Group {
            if let image { Image(nsImage: image).resizable() } else { Image(systemName: "puzzlepiece.extension").resizable().scaledToFit().foregroundStyle(.secondary) }
        }
        .frame(width: size, height: size)
    }

    private func about(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                icon(row.icon ?? detail?.icon(for: CGSize(width: 40, height: 40)), 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name).font(.headline)
                    if let version = detail?.displayVersion { Text("Version \(version)").font(.callout).foregroundStyle(.secondary) }
                }
            }
            if let trouble = extensions.troubles[row.id] { Label(trouble, systemImage: "exclamationmark.triangle").font(.callout) }
            if let text = detail?.displayDescription, !text.isEmpty { Text(text).lineLimit(3) }
            if let detail { Text(Extensions.explain(detail.requestedPermissions, detail.allRequestedMatchPatterns)).font(.callout).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            if let known = row.known {
                Toggle("Show in the toolbar", isOn: Binding { known.isInToolbar } set: { extensions.setInToolbar(row.id, $0) }).disabled(!known.isOn)
                HStack {
                    if let url = extensions.running[row.id]?.optionsPageURL { Button("Options…") { AppDelegate.shared?.visit(url) } }
                    if known.isOn { Button("Restart") { Task { await extensions.restart(row.id, in: window) } }.disabled(extensions.restarting.contains(row.id)) }
                    Button(known.isFromSafari ? "Delete Its Data…" : "Remove…") { remove(known) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: false)
    }

    private func remove(_ one: Extensions.Known) {
        Task {
            let alert = NSAlert()
            alert.messageText = one.isFromSafari ? String(localized: "Turn off “\(one.name)” and delete its data?") : String(localized: "Remove “\(one.name)” and its data?")
            alert.informativeText = String(localized: "What it has saved in this browser is lost, such as its settings and that you are signed in. Safari isn’t changed.")
            alert.addButton(withTitle: one.isFromSafari ? String(localized: "Delete Data") : String(localized: "Remove")).hasDestructiveAction = true
            alert.addButton(withTitle: String(localized: "Cancel"))
            if await alert.show(in: window) == .alertFirstButtonReturn { await extensions.remove(one.id) }
        }
    }
}
