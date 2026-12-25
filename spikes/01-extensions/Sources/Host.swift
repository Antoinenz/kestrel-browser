import AppKit
import WebKit

struct KnownExtension {
    let name: String
    let path: String
    /// Websites address an extension by this ID. For Safari extensions it is "bundle id (team id)",
    /// and account.proton.me only talks to exactly this one.
    let identifier: String
    let baseURL: URL

    static let proton = KnownExtension(
        name: "proton",
        path: "/Applications/Proton Pass for Safari.app/Contents/PlugIns/Safari Extension.appex",
        identifier: "me.proton.pass.catalyst.safari-extension (2SB5Z68H26)",
        baseURL: URL(string: "webkit-extension://6f1f3a52-54a5-4f0e-9a50-0d6a5b1c7e01")!)
    static let ubol = KnownExtension(
        name: "ubol",
        path: "/Applications/uBlock Origin Lite.app/Contents/PlugIns/uBlock Origin Lite Extension.appex",
        identifier: "net.raymondhill.uBlock-Origin-Lite.Extension (WY4R6PNRF6)",
        baseURL: URL(string: "webkit-extension://b9c3c0de-7a0e-4b57-8f2f-2f1d5d0e7e02")!)
}

@MainActor final class ExtensionHost: NSObject, WKWebExtensionControllerDelegate {
    let controller: WKWebExtensionController
    lazy var browser = Browser(controller: controller)
    /// Automated runs never touch the real clipboard.
    let allowsClipboard: Bool
    var popupShown: ((WKWebExtension.Action) -> Void)?

    init(persistent: Bool, allowsClipboard: Bool) {
        let id = UUID(uuidString: "3B0F2E0C-5B0B-4C39-9A0B-51D1E0C0A001")!
        controller = WKWebExtensionController(configuration: persistent ? .init(identifier: id) : .nonPersistent())
        self.allowsClipboard = allowsClipboard
        super.init()
        controller.delegate = self
        controller.didOpenWindow(browser)
        controller.didFocusWindow(browser)
    }

    func load(_ known: KnownExtension) async throws -> WKWebExtensionContext {
        guard let bundle = Bundle(path: known.path) else { throw CocoaError(.fileNoSuchFile) }
        let ext = try await WKWebExtension(appExtensionBundle: bundle)
        let context = WKWebExtensionContext(for: ext)
        context.uniqueIdentifier = known.identifier
        context.baseURL = known.baseURL
        context.isInspectable = true
        for p in ext.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: p) }
        for m in ext.allRequestedMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: m) }
        let t = Date()
        try controller.load(context)
        log("\(known.name): loaded \(ext.version ?? "?") in \(ms(since: t)) ms")
        browser.contexts.append(context)
        browser.refreshButtons()
        return context
    }

    func reportErrors(_ context: WKWebExtensionContext) {
        let name = context.webExtension.displayName ?? "?"
        log("\(name): \(context.errors.count) errors, all hosts: \(context.hasAccessToAllHosts), rules: \(context.hasContentModificationRules)")
        for e in context.errors { log("  error: \(e.localizedDescription)") }
    }

    // MARK: Windows and tabs

    func webExtensionController(_ c: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [browser] }
    func webExtensionController(_ c: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { browser }

    func webExtensionController(_ c: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        log("\(context.webExtension.displayName ?? "?") opens tab: \(redacted(configuration.url))")
        let tab = configuration.url.map { browser.open($0, select: configuration.shouldBeActive) }
            ?? browser.addTab(select: configuration.shouldBeActive)
        completionHandler(tab, nil)
    }

    func webExtensionController(_ c: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        log("opens window as tabs: \(configuration.tabURLs.map { redacted($0) })")
        configuration.tabURLs.forEach { browser.open($0) }
        completionHandler(browser, nil)
    }

    func webExtensionController(_ c: WKWebExtensionController, openOptionsPageFor context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        if let url = context.optionsPageURL { browser.open(url) }
        completionHandler(nil)
    }

    // MARK: Permissions. Everything the manifest asks for is granted at load; later requests are granted and logged.

    func webExtensionController(_ c: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        log("asks for permissions: \(permissions.map(\.rawValue).sorted())")
        completionHandler(permissions, nil)
    }
    func webExtensionController(_ c: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        log("asks for URLs: \(urls.map { redacted($0) })")
        completionHandler(urls, nil)
    }
    func webExtensionController(_ c: WKWebExtensionController, promptForPermissionMatchPatterns patterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        log("asks for patterns: \(patterns.map(\.string))")
        completionHandler(patterns, nil)
    }

    // MARK: Toolbar button and popup

    func webExtensionController(_ c: WKWebExtensionController, didUpdate action: WKWebExtension.Action, forExtensionContext context: WKWebExtensionContext) {
        log("\(context.webExtension.displayName ?? "?") updates its button")
        browser.refreshButtons()
    }
    func webExtensionController(_ c: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        log("\(context.webExtension.displayName ?? "?") popup ready")
        if let popupShown {
            popupShown(action)
        } else {
            action.popupWebView?.isInspectable = true
            let anchor = browser.button(for: context)
            action.popupPopover?.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
        completionHandler(nil)
    }

    // MARK: Native messages

    func webExtensionController(_ c: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier id: String?,
                                for context: WKWebExtensionContext, replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        let object = (message as? String)
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? message as? [String: Any]
        let type = object?.keys.first ?? "?"
        // `credentials` and `refreshCredentials` hold login tokens: only ever log the name.
        log("native message: \(type)")
        switch type {
        case "readFromClipboard":
            replyHandler(allowsClipboard ? NSPasteboard.general.string(forType: .string) : nil, nil)
        case "writeToClipboard":
            if allowsClipboard, let text = (object?[type] as? [String: Any])?["Content"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            replyHandler(nil, nil)
        case "fetchRelatedOrigins":
            let url = ((object?[type] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:))
            Task { replyHandler(await relatedOrigins(url), nil) }
        default:
            replyHandler(nil, nil)
        }
    }

    func webExtensionController(_ c: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        log("native port requested: \(port.applicationIdentifier ?? "-")")
        completionHandler(CocoaError(.featureUnsupported))
    }

    private func relatedOrigins(_ url: URL?) async -> String? {
        guard let url, url.scheme == "https", url.path == "/.well-known/webauthn",
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse else { return nil }
        let reply: [String: Any] = ["status": http.statusCode, "finalUrl": http.url?.absoluteString ?? url.absoluteString,
                                    "body": String(decoding: data, as: UTF8.self)]
        return (try? JSONSerialization.data(withJSONObject: reply)).map { String(decoding: $0, as: UTF8.self) }
    }
}

func ms(since t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }
