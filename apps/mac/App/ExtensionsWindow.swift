import SwiftUI
import UniformTypeIdentifiers

/// Which extensions a profile uses.
struct ExtensionsView: View {
    let extensions: Extensions
    @State private var found: [Extensions.Found] = []
    @State private var isAdding = false

    var body: some View {
        Form {
            Section {
                ForEach(extensions.known) { one in row(one) }
                ForEach(new) { one in
                    Toggle(isOn: Binding { false } set: { _ in Task { await extensions.add(one.path, in: window) } }) { title(one.name, one.icon) }
                }
                if extensions.known.isEmpty, new.isEmpty { Text("None found on this Mac").foregroundStyle(.secondary) }
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Extensions made for Safari work here. Install one from the App Store, then turn it on in this list. Private windows don’t use extensions.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("Safari Extensions in the App Store…") { NSWorkspace.shared.open(URL(string: "macappstore://apps.apple.com/story/id1377753262")!) }
                        Button("Add from a Folder or ZIP…") { isAdding = true }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $isAdding, allowedContentTypes: [.folder, .zip]) { result in
            if case .success(let url) = result { Task { await extensions.add(url.path, in: window) } }
        }
        .onAppear { found = Extensions.installed() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in found = Extensions.installed() }
    }

    private var window: NSWindow? { AppDelegate.shared?.panels.window("Extensions") }
    private var new: [Extensions.Found] { found.filter { one in !extensions.known.contains { $0.id == one.id } } }

    private func title(_ name: String, _ icon: NSImage?) -> some View {
        HStack(spacing: 10) {
            Group { if let icon { Image(nsImage: icon).resizable() } else { Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary) } }
                .frame(width: 24, height: 24)
            Text(name)
        }
    }

    @ViewBuilder private func row(_ one: Extensions.Known) -> some View {
        let context = extensions.running[one.id]
        Toggle(isOn: Binding { one.isOn } set: { isOn in if isOn { Task { await extensions.turnOn(one.id) } } else { extensions.turnOff(one.id) } }) {
            title(one.name, context?.webExtension.icon(for: CGSize(width: 24, height: 24)) ?? found.first { $0.id == one.id }?.icon)
            if let trouble = extensions.troubles[one.id] { Text(trouble) } else if let version = context?.webExtension.displayVersion { Text("Version \(version)") }
        }
        .contextMenu {
            Toggle("Show in Toolbar", isOn: Binding { one.isInToolbar } set: { extensions.setInToolbar(one.id, $0) })
            if let url = context?.optionsPageURL { Button("Options…") { AppDelegate.shared?.visit(url) } }
            Divider()
            Button("Remove with Its Data") { Task { await extensions.remove(one.id) } }
        }
    }
}
