import BrowserCore
import SwiftUI

/// Names, colours and deleting. A page of the settings.
struct ProfilesPage: View {
    let session: Session
    @State private var selected: Int64?

    private var one: Profile? { session.profiles[selected] ?? session.profiles.all.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                VStack(spacing: 0) {
                    List(session.profiles.all, id: \.id, selection: $selected) { info in
                        HStack(spacing: 8) {
                            Image(nsImage: info.picture(20))
                            Text(info.name).lineLimit(1)
                        }
                        .padding(.vertical, 2)
                    }
                    .listStyle(.bordered)
                }
                .frame(width: 214)
                if let one { about(one).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
            }
            .frame(height: 210)
            Text("Each profile has its own windows, logins, history, bookmarks and extensions.").font(.callout).foregroundStyle(.secondary)
            Button("New Profile…") {
                Task { if let new = await session.askForNewProfile(in: window) { selected = new.id } }
            }
        }
        .onAppear { selected = selected ?? session.current.id }
    }

    private var window: NSWindow? { AppDelegate.shared?.panels.window("Settings") }

    private func about(_ one: Profile) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: one.picture(40))
                TextField("Name", text: Binding { one.name } set: { session.profiles.change(one.id, name: $0) }).labelsHidden().textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 8) {
                ForEach(ProfileColor.allCases, id: \.self) { color in
                    Button { session.profiles.change(one.id, color: color) } label: {
                        Circle().fill(Color(nsColor: color.color)).frame(width: 20, height: 20)
                            .overlay { if one.shade == color { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) } }
                    }
                    .buttonStyle(.plain)
                    .help(color.name)
                    .accessibilityLabel(color.name)
                    .accessibilityAddTraits(one.shade == color ? .isSelected : [])
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button("Open") { session.show(one) }
                Button("Delete…") { Task { await session.askToDelete(one, in: window) } }.disabled(session.profiles.all.count < 2)
            }
        }
    }
}
