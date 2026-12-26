import AppKit
import BrowserCore
import Collaboration
import Observation
import WebKit

/// Names, colours and photos of the profiles. `OpenProfile` is one in use.
@Observable final class Profiles {
    /// The oldest first. Never empty.
    private(set) var all: [Profile]
    /// That of the user's account on this Mac, if there is one.
    private(set) var accountPhoto: NSImage?
    /// Those the user has chosen, by what the web engine calls the profile.
    private var photos: [String: NSImage] = [:]
    @ObservationIgnored private let folder: URL
    /// So that windows can show it.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let storage: Storage

    init(storage: Storage, folder: URL) throws {
        (self.storage, self.folder) = (storage, folder)
        all = try storage.profiles()
        // Checks leave nothing in WebKit's folders.
        let data = Session.isCheck ? ProcessInfo.processInfo.environment["CHECK_PROFILE"] ?? "" : UUID().uuidString
        if all.isEmpty { all = [try storage.addProfile(name: String(localized: "Personal"), data: data, color: ProfileColor.blue.rawValue, photo: ProfilePhoto.account.rawValue)] }
        for info in all where info.photo == ProfilePhoto.file.rawValue { photos[info.data] = NSImage(contentsOf: photoFile(info)) }
        Task { [weak self] in
            guard let data = await Self.readAccountPhoto() else { return }
            self?.accountPhoto = NSImage(data: data)
            self?.onChange()
        }
    }

    /// Again, after another device has changed something.
    func read() {
        storage.flush()
        guard let now = try? storage.profiles(), !now.isEmpty, now != all else { return }
        all = now
        onChange()
    }

    subscript(id: Int64?) -> Profile? { all.first { $0.id == id } }

    func add(_ name: String) throws -> Profile {
        let color = ProfileColor.allCases.first { color in !all.contains { $0.shade == color } } ?? .blue
        let new = try storage.addProfile(name: name, data: UUID().uuidString, color: color.rawValue, photo: "")
        all.append(new)
        onChange()
        return new
    }
    func change(_ id: Int64, name: String? = nil, color: ProfileColor? = nil, photo: ProfilePhoto? = nil) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        if let name { all[i].name = name }
        if let color { all[i].color = color.rawValue }
        if let photo { all[i].photo = photo.rawValue }
        // An empty field while typing is not a name.
        if !all[i].name.trimmingCharacters(in: .whitespaces).isEmpty { storage.changeProfile(id: id, name: all[i].name, color: all[i].color, photo: all[i].photo) }
        onChange()
    }
    func remove(_ id: Int64) {
        all.removeAll { $0.id == id }
        storage.removeProfile(id: id)
        onChange()
    }

    // MARK: Pictures

    func photoFile(_ info: Profile) -> URL { folder.appending(path: "Photos/\(info.data).png") }
    /// A photo from a file. False if there is no picture in it.
    func usePhoto(_ url: URL, for id: Int64) -> Bool {
        let isOpen = url.startAccessingSecurityScopedResource()
        defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
        guard let info = self[id], let data = NSImage(contentsOf: url).flatMap(Self.small) else { return false }
        let file = photoFile(info)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return false }
        photos[info.data] = NSImage(data: data)
        change(id, photo: .file)
        return true
    }

    /// Its photo, or its first letter on its colour. Always round.
    func picture(_ info: Profile, _ size: CGFloat) -> NSImage {
        let photo = switch ProfilePhoto(rawValue: info.photo) { case .account: accountPhoto; case .file: photos[info.data]; default: nil as NSImage? }
        let letter = info.name.trimmingCharacters(in: .whitespaces).prefix(1).uppercased(), fill = info.shade.color
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { box in
            let circle = NSBezierPath(ovalIn: box)
            // Also behind a photo, which may be see-through.
            fill.setFill()
            circle.fill()
            if let photo {
                circle.addClip()
                NSGraphicsContext.current?.imageInterpolation = .high
                photo.draw(in: box)
                return true
            }
            let text = NSAttributedString(string: letter, attributes: [.font: NSFont.systemFont(ofSize: size * 0.58, weight: .semibold), .foregroundColor: NSColor.white])
            let place = text.size()
            text.draw(at: NSPoint(x: box.midX - place.width / 2, y: box.midY - place.height / 2))
            return true
        }
        image.accessibilityDescription = info.name
        return image
    }

    /// The middle of a picture, as a small square.
    private nonisolated static func small(_ image: NSImage) -> Data? {
        let side = 256, from = min(image.size.width, image.size.height)
        guard from > 0, let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: NSRect(x: (image.size.width - from) / 2, y: (image.size.height - from) / 2, width: from, height: from), operation: .copy, fraction: 1)
        return bitmap.representation(using: .png, properties: [:])
    }
    /// Away from the main thread, because it takes a moment. The checks don't show whose Mac they run on.
    @concurrent private nonisolated static func readAccountPhoto() async -> Data? {
        if await Session.isCheck { return NSImage(systemSymbolName: "bird.fill", accessibilityDescription: nil).flatMap(small) }
        return CBUserIdentity(posixUID: getuid(), authority: .default())?.image.flatMap(small)
    }
}

/// What stands for a profile. Kept by these names, so they must not change.
enum ProfilePhoto: String { case letter = "", account, file }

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
        for path in ["Icons/\(info.data)", "Keys/\(info.data)", "Extensions/\(info.data).json", "Certificates/\(info.data).json", "Photos/\(info.data).png"] { try? files.removeItem(at: folder.appending(path: path)) }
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
        var own: [NSMenuItem] = []
        if profile.id == nil {
            let item = NSMenuItem(title: String(localized: "Private Window"), action: nil, keyEquivalent: "")
            item.subtitle = String(localized: "Keeps no history and no cookies")
            item.show(NSImage(systemSymbolName: "hand.raised.circle", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 22, weight: .regular)))
            own = [item, .separator()]
        }
        return NSMenu(own + session.profileItems(for: self, isLarge: true) + [.separator()] + [Command.newWindow, .newPrivateWindow].map { $0.item(for: self) }
            + [.separator(), Command.deleteData.item(for: self)])
    }
}
extension Session {
    /// Large ones say what is open in each profile.
    func profileItems(for window: BrowserWindow?, isLarge: Bool = false) -> [NSMenuItem] {
        profiles.all.map { info in
            let item = NSMenuItem.action(info.name) { [weak self] in self?.show(info) }
            item.show(profiles.picture(info, isLarge ? 28 : 16))
            item.state = window?.profile.id == info.id ? .on : .off
            if isLarge { item.subtitle = open(in: info) }
            return item
        } + [.separator(), Command.newProfile.item, Command.profiles.item].map { item in
            if item.action != nil { item.target = NSApp.delegate }
            return item
        }
    }
    private func open(in info: Profile) -> String {
        let mine = windows.filter { $0.profile.id == info.id }, tabs = mine.reduce(0) { $0 + $1.tabs.count }
        switch (mine.count, tabs) {
        case (0, _): return String(localized: "Not open")
        case (1, 1): return String(localized: "1 tab")
        case (1, _): return String(localized: "\(tabs) tabs")
        default: return String(localized: "\(tabs) tabs in \(mine.count) windows")
        }
    }
}
