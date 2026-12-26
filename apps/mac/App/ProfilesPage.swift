import BrowserCore
import SwiftUI

/// Names, pictures and deleting. A page of the settings.
struct ProfilesPage: View {
    let session: Session
    @State private var selected: Int64?
    @State private var isChoosing = false

    private var one: Profile? { session.profiles[selected] ?? session.profiles.all.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                VStack(spacing: 0) {
                    List(session.profiles.all, id: \.id, selection: $selected) { info in
                        HStack(spacing: 8) {
                            Image(nsImage: session.profiles.picture(info, 20))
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
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result, let one, !session.profiles.usePhoto(url, for: one.id) { NSSound.beep() }
        }
    }

    private var window: NSWindow? { AppDelegate.shared?.panels.window("Settings") }

    private func about(_ one: Profile) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: session.profiles.picture(one, 56))
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name", text: Binding { one.name } set: { session.profiles.change(one.id, name: $0) }).labelsHidden().textFieldStyle(.roundedBorder)
                    Menu("Change Picture") {
                        Button("Choose a Photo…") { isChoosing = true }
                        if session.profiles.accountPhoto != nil { Button("Use the Photo of My Mac Account") { session.profiles.change(one.id, photo: .account) } }
                        Button("Use the First Letter") { session.profiles.change(one.id, photo: .letter) }
                    }
                    .fixedSize()
                }
            }
            // What the letter lies on.
            HStack(spacing: 8) {
                ForEach(ProfileColor.allCases, id: \.self) { color in
                    Button { session.profiles.change(one.id, color: color, photo: .letter) } label: {
                        Circle().fill(Color(nsColor: color.color)).frame(width: 20, height: 20)
                            .overlay { if one.shade == color, one.photo.isEmpty { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) } }
                    }
                    .buttonStyle(.plain)
                    .help(color.name)
                    .accessibilityLabel(color.name)
                    .accessibilityAddTraits(one.shade == color && one.photo.isEmpty ? .isSelected : [])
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
