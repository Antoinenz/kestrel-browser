import AppKit
import BrowserCore
import Observation
import WebKit

/// Names and colours of the profiles. `OpenProfile` is one in use.
@Observable final class Profiles {
    /// The oldest first. Never empty.
    private(set) var all: [Profile]
    /// So that windows can show it.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let storage: Storage

    init(storage: Storage) throws {
        self.storage = storage
        all = try storage.profiles()
        // Checks leave nothing in WebKit's folders.
        let data = Session.isCheck ? ProcessInfo.processInfo.environment["CHECK_PROFILE"] ?? "" : UUID().uuidString
        if all.isEmpty { all = [try storage.addProfile(name: String(localized: "Personal"), data: data, color: ProfileColor.blue.rawValue)] }
    }

    subscript(id: Int64?) -> Profile? { all.first { $0.id == id } }

    func add(_ name: String) throws -> Profile {
        let color = ProfileColor.allCases.first { color in !all.contains { $0.shade == color } } ?? .blue
        let new = try storage.addProfile(name: name, data: UUID().uuidString, color: color.rawValue)
        all.append(new)
        onChange()
        return new
    }
    func change(_ id: Int64, name: String? = nil, color: ProfileColor? = nil) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        if let name { all[i].name = name }
        if let color { all[i].color = color.rawValue }
        // An empty field while typing is not a name.
        if !all[i].name.trimmingCharacters(in: .whitespaces).isEmpty { storage.changeProfile(id: id, name: all[i].name, color: all[i].color) }
        onChange()
    }
    func remove(_ id: Int64) {
        all.removeAll { $0.id == id }
        storage.removeProfile(id: id)
        onChange()
    }
}

/// Kept by these names, so they must not change.
enum ProfileColor: String, CaseIterable {
    case blue, purple, pink, red, orange, green, teal, gray

    var color: NSColor {
        switch self {
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .pink: .systemPink
        case .red: .systemRed
        case .orange: .systemOrange
        case .green: .systemGreen
        case .teal: .systemTeal
        case .gray: .systemGray
        }
    }
    var name: String {
        switch self {
        case .blue: String(localized: "Blue")
        case .purple: String(localized: "Purple")
        case .pink: String(localized: "Pink")
        case .red: String(localized: "Red")
        case .orange: String(localized: "Orange")
        case .green: String(localized: "Green")
        case .teal: String(localized: "Teal")
        case .gray: String(localized: "Gray")
        }
    }
}

extension Profile {
    /// Those from before there were colours are blue.
    var shade: ProfileColor { ProfileColor(rawValue: color) ?? .blue }

    /// Its first letter on its colour.
    func picture(_ size: CGFloat) -> NSImage {
        let letter = name.trimmingCharacters(in: .whitespaces).prefix(1).uppercased(), fill = shade.color
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { box in
            fill.setFill()
            NSBezierPath(ovalIn: box).fill()
            let text = NSAttributedString(string: letter, attributes: [.font: NSFont.systemFont(ofSize: size * 0.58, weight: .semibold), .foregroundColor: NSColor.white])
            let place = text.size()
            text.draw(at: NSPoint(x: box.midX - place.width / 2, y: box.midY - place.height / 2))
            return true
        }
        image.accessibilityDescription = name
        return image
    }
}

// MARK: - Making and deleting

extension Session {
    /// Asks for a name. Nothing if the user changes their mind.
    func askForNewProfile(in window: NSWindow?) async -> Profile? {
        let field = NSTextField(string: "")
        field.placeholderString = String(localized: "Name, such as Work")
        field.setFrameSize(NSSize(width: 230, height: 22))
        let alert = NSAlert()
        alert.messageText = String(localized: "New profile")
        alert.informativeText = String(localized: "A profile has its own windows, logins, history, bookmarks and extensions.")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Create"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard await alert.show(in: window) == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        return try? profiles.add(name.isEmpty ? String(localized: "Profile \(profiles.all.count + 1)") : name)
    }

    /// Asks, and then deletes the profile with everything in it.
    func askToDelete(_ info: Profile, in window: NSWindow?) async {
        let alert = NSAlert()
        alert.messageText = String(localized: "Delete the profile “\(info.name)”?")
        alert.informativeText = String(localized: "Its windows close, and its history, bookmarks, logins and extensions are deleted. This can’t be undone. Downloads stay.")
        alert.addButton(withTitle: String(localized: "Delete")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        if await alert.show(in: window) == .alertFirstButtonReturn { await delete(info) }
    }

    func delete(_ info: Profile) async {
        // There is always one.
        guard profiles.all.count > 1, profiles[info.id] != nil else { return }
        AppDelegate.shared?.closeLibrary(of: info.id)
        close(info)
        profiles.remove(info.id)
        if windows.isEmpty { newWindow() }
        await clean(info)
    }

    /// WebKit lets go of a profile's data only some seconds after its last page is gone. What does not work now is done
    /// after the next start.
    private func clean(_ info: Profile) async {
        let files = FileManager.default
        for path in ["Icons/\(info.data)", "Keys/\(info.data)", "Extensions/\(info.data).json", "Certificates/\(info.data).json"] { try? files.removeItem(at: folder.appending(path: path)) }
        guard let uuid = UUID(uuidString: info.data) else { return storage.forgetProfile(id: info.id) }
        for _ in 0..<20 {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: uuid)
                // WebKit leaves what extensions have saved.
                if let name = Bundle.main.bundleIdentifier {
                    try? files.removeItem(at: URL.libraryDirectory.appending(path: "WebKit/\(name)/WebExtensions/\(info.data)"))
                }
                return storage.forgetProfile(id: info.id)
            } catch { try? await Task.sleep(for: .seconds(2)) }
        }
    }
    /// For those that could not be deleted completely before the app quit. WebKit crashes if this comes before anything else.
    func finishDeleting() {
        guard let left = try? storage.removedProfiles(), !left.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .seconds(10))
            for info in left { await clean(info) }
        }
    }
}

// MARK: - Menus

extension BrowserWindow {
    /// To go to another profile, and what belongs to this one.
    func profileMenu() -> NSMenu {
        let own: [NSMenuItem] = profile.id == nil ? [.sectionHeader(title: String(localized: "Private Window"))] : []
        return NSMenu(own + session.profileItems(for: self) + [.separator()] + [Command.newWindow, .newPrivateWindow].map { $0.item(for: self) }
            + [.separator(), Command.deleteData.item(for: self)])
    }
}
extension Session {
    func profileItems(for window: BrowserWindow?) -> [NSMenuItem] {
        profiles.all.map { info in
            let item = NSMenuItem.action(info.name) { [weak self] in self?.show(info) }
            item.image = info.picture(16)
            item.state = window?.profile.id == info.id ? .on : .off
            return item
        } + [.separator(), Command.newProfile.item, Command.profiles.item].map { item in
            if item.action != nil { item.target = NSApp.delegate }
            return item
        }
    }
}
