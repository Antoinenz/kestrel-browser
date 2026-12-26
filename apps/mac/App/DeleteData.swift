import AppKit
import WebKit

/// Deleting what browsing leaves behind, all of it or that of one site.
extension BrowserWindow {
    @objc func deleteData(_ sender: Any?) {
        guard profile.id != nil else { return }
        let spans: [(String, TimeInterval)] = [
            (String(localized: "The last hour"), 3600), (String(localized: "The last 24 hours"), 86400), (String(localized: "The last 7 days"), 7 * 86400),
            (String(localized: "The last 4 weeks"), 28 * 86400), (String(localized: "All time"), .infinity),
        ]
        let span = NSPopUpButton()
        span.addItems(withTitles: spans.map(\.0))
        let history = NSButton(checkboxWithTitle: String(localized: "History"), target: nil, action: nil)
        let cookies = NSButton(checkboxWithTitle: String(localized: "Cookies and other site data"), target: nil, action: nil)
        let files = NSButton(checkboxWithTitle: String(localized: "Saved copies of pictures and files"), target: nil, action: nil)
        for box in [history, cookies, files] { box.state = .on }
        let stack = NSStackView(views: [span, history, cookies, files])
        (stack.orientation, stack.alignment, stack.spacing) = (.vertical, .leading, 8)
        stack.setFrameSize(stack.fittingSize)

        let alert = NSAlert()
        alert.messageText = String(localized: "Delete browsing data?")
        alert.informativeText = String(localized: "Without its cookies, a site no longer knows that you are signed in. Bookmarks and downloads stay.")
        alert.accessoryView = stack
        alert.addButton(withTitle: String(localized: "Delete")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        window.makeKeyAndOrderFront(nil)
        Task {
            guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
            let since = Date.now.addingTimeInterval(-min(spans[max(0, span.indexOfSelectedItem)].1, 4e9))
            await profile.delete(since: since, history: history.state == .on, sites: cookies.state == .on, files: files.state == .on)
            session.historyChanged()
        }
    }

    func deleteSite(_ host: String) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Delete everything \(host) has saved?")
        alert.informativeText = String(localized: "If you are signed in there, you will be signed out. The history stays.")
        alert.addButton(withTitle: String(localized: "Delete")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        Task {
            guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
            await profile.delete(of: host)
            selected?.reload()
        }
    }
}

extension OpenProfile {
    /// Copies that only make pages load faster.
    private static let fileTypes: Set = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeOfflineWebApplicationCache]

    func delete(since: Date, history: Bool, sites: Bool, files: Bool) async {
        if history { core.forgetPagesSince(start: Int64(since.timeIntervalSince1970)) }
        let types = (sites ? WKWebsiteDataStore.allWebsiteDataTypes().subtracting(Self.fileTypes) : []).union(files ? Self.fileTypes : [])
        if !types.isEmpty { await store.removeData(ofTypes: types, modifiedSince: since) }
    }
    /// WebKit files data under the site's main name, so that of its other parts goes too.
    func delete(of host: String) async { await remove(WKWebsiteDataStore.allWebsiteDataTypes(), of: host) }
    /// Also the copies that the site's own scripts keep. It still knows who is signed in.
    func deleteCopies(of host: String) async { await remove(Self.fileTypes.union([WKWebsiteDataTypeFetchCache]), of: host) }
    private func remove(_ types: Set<String>, of host: String) async {
        let records = await store.dataRecords(ofTypes: types).filter { host == $0.displayName || host.hasSuffix("." + $0.displayName) }
        await store.removeData(ofTypes: types, for: records)
    }
}
