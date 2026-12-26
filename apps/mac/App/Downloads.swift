import AppKit
import WebKit

/// Files on their way to the Downloads folder, and those that have arrived since the app was opened.
final class Downloads: NSObject, WKDownloadDelegate {
    final class Item {
        enum State { case running, done, failed(String) }
        fileprivate(set) var state = State.running
        fileprivate(set) var file: URL?
        fileprivate let download: WKDownload
        fileprivate init(_ download: WKDownload) { self.download = download }
        var progress: Progress { download.progress }
        var name: String { file?.lastPathComponent ?? String(localized: "File") }
    }
    private(set) var items: [Item] = []
    var isRunning: Bool { items.contains { if case .running = $0.state { true } else { false } } }
    /// One per window, by window id.
    var onChange: [Int64: () -> Void] = [:]
    var folder: URL { elsewhere ?? Settings.downloads }
    /// Checks put files elsewhere.
    var elsewhere: URL?

    func add(_ download: WKDownload) {
        download.delegate = self
        items.insert(Item(download), at: 0)
        changed()
    }
    func cancel(_ item: Item) {
        Task {
            _ = await item.download.cancel()
            items.removeAll { $0 === item }
            changed()
        }
    }
    func clear() {
        items.removeAll { if case .running = $0.state { false } else { true } }
        changed()
    }
    private func changed() { onChange.values.forEach { $0() } }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let name = suggestedFilename.split(separator: "/").last.map { String($0.drop { $0 == "." }) } ?? ""
        let file = free(name.isEmpty ? "download" : name)
        guard let item = item(download) else { return nil }
        item.file = file
        // Shows the progress in the Finder and on the Downloads folder in the Dock.
        let progress = download.progress
        (progress.kind, progress.fileOperationKind, progress.fileURL) = (.file, .downloading, file)
        progress.publish()
        changed()
        return file
    }

    /// `name.zip`, or `name 2.zip` if there is one already.
    private func free(_ name: String) -> URL {
        let taken = Set(items.compactMap(\.file))
        let base = (name as NSString).deletingPathExtension, ending = (name as NSString).pathExtension
        for n in 1... {
            let file = folder.appending(path: n == 1 ? name : "\(base) \(n)" + (ending.isEmpty ? "" : "." + ending))
            if !taken.contains(file), !FileManager.default.fileExists(atPath: file.path) { return file }
        }
        return folder
    }
    private func item(_ download: WKDownload) -> Item? { items.first { $0.download === download } }

    func downloadDidFinish(_ download: WKDownload) {
        download.progress.unpublish()
        guard let item = item(download), var file = item.file else { return }
        // Makes the Mac ask before it opens a program from the web.
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
                                       kLSQuarantineDataURLKey as String: download.originalRequest?.url?.absoluteString ?? ""]
        try? file.setResourceValues(values)
        item.state = .done
        // The Downloads folder in the Dock bounces.
        DistributedNotificationCenter.default().post(name: Notification.Name("com.apple.DownloadFileFinished"), object: file.path)
        changed()
    }
    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        download.progress.unpublish()
        Trail.add("download failed", error)
        item(download)?.state = .failed(error.localizedDescription)
        changed()
    }

    // MARK: Menu

    func menu() -> NSMenu {
        let menu = NSMenu()
        for item in items.prefix(15) {
            let entry = NSMenuItem.action(item.name) { if let file = item.file { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
            switch item.state {
            case .running:
                entry.subtitle = item.progress.localizedAdditionalDescription
                entry.submenu = NSMenu()
                entry.submenu!.addItem(.action(String(localized: "Cancel Download")) { [weak self] in self?.cancel(item) })
            case .done: entry.subtitle = String(localized: "Show in Finder")
            case .failed(let reason): entry.subtitle = reason
            }
            menu.addItem(entry)
        }
        if !items.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.action(String(localized: "Clear List")) { [weak self] in self?.clear() })
        }
        let open = Command.downloads.item
        open.target = NSApp.delegate
        menu.addItem(open)
        return menu
    }
}
