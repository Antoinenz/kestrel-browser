import WebKit

/// The text a page was made from. It belongs to the tab that shows it, so it is gone with the tab and the site is never asked
/// for it again.
struct PageSource {
    static let scheme = "view-source"
    let url: URL, title: String, data: Data, encoding: String?

    /// WebKit still has it for the page in front. There is no public way to it: a web archive holds the page as scripts have changed it.
    private static let get = Selector(("_getMainResourceDataWithCompletionHandler:"))
    static let isThere = WKWebView.instancesRespond(to: get)
    init?(of tab: Tab) async {
        guard Self.isThere, let view = tab.webView, let page = tab.url, let url = URL(string: Self.scheme + ":" + page.absoluteString) else { return nil }
        (self.url, title) = (url, String(localized: "Source of \(tab.title)"))
        let found: Data? = await withCheckedContinuation { done in
            let answer: @convention(block) (NSData?, NSError?) -> Void = { data, _ in done.resume(returning: data as Data?) }
            view.perform(Self.get, with: answer)
        }
        guard let found else { return nil }
        data = found
        encoding = try? await view.callAsyncJavaScript("return document.characterSet", contentWorld: .defaultClient) as? String
    }
}

/// Answers for addresses such as view-source:https://a.example, but only in the tab that was opened for this one.
final class SourceReader: NSObject, WKURLSchemeHandler {
    func webView(_ view: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let source = (view.navigationDelegate as? Tab)?.source, source.url == url, task.request.mainDocumentURL == url else {
            let text = String(localized: "Open the page itself, and view its source from there.")
            return task.didFailWithError(NSError(domain: PageSource.scheme, code: 1, userInfo: [NSLocalizedDescriptionKey: text]))
        }
        task.didReceive(URLResponse(url: url, mimeType: "text/plain", expectedContentLength: source.data.count, textEncodingName: source.encoding))
        task.didReceive(source.data)
        task.didFinish()
    }
    func webView(_ view: WKWebView, stop task: any WKURLSchemeTask) {}
}

extension BrowserWindow {
    /// In a new tab beside the page.
    @objc func viewSource(_ sender: Any?) {
        guard let tab = selected else { return }
        Task {
            guard let source = await PageSource(of: tab) else { return NSSound.beep() }
            // WebKit asks for the text a little later.
            open(URLRequest(url: source.url), from: tab, select: true).source = source
        }
    }
}
