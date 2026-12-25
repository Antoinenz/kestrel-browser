import AppKit
import WebKit

/// The sites' small pictures, by host. Kept on disk too, so restored tabs have theirs before their page is loaded.
final class Icons {
    private let folder: URL?
    private var known: [String: NSImage] = [:]
    private var asked: Set<String> = []

    init(folder: URL?) { self.folder = folder }

    func icon(for url: URL?) -> NSImage? {
        guard let host = url?.host(), !host.isEmpty else { return nil }
        if let image = known[host] { return image }
        // Looks on disk once. A missing file would otherwise be looked for each time the tabs are drawn.
        guard asked.insert(host).inserted, let file = file(host), let image = (try? Data(contentsOf: file)).flatMap(NSImage.init(data:)) else { return nil }
        image.size = NSSize(width: 16, height: 16)
        known[host] = image
        return image
    }

    /// Asks the page for its icon and fetches that. Once per site while the app runs.
    func find(for view: WKWebView, at url: URL) async {
        guard let host = url.host(), fetched.insert(host).inserted else { return }
        let script = "return document.querySelector('link[rel~=icon]')?.href ?? new URL('/favicon.ico', location).href"
        guard let link = try? await view.callAsyncJavaScript(script, contentWorld: .defaultClient) as? String, let from = URL(string: link),
              let (data, reply) = try? await OpenProfile.web.data(from: from), (reply as? HTTPURLResponse)?.statusCode ?? 200 == 200,
              let small = Self.shrink(data), let image = NSImage(data: small) else { return }
        image.size = NSSize(width: 16, height: 16)
        known[host] = image
        guard let file = file(host) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? small.write(to: file, options: .atomic)
    }
    private var fetched: Set<String> = []

    private func file(_ host: String) -> URL? { folder?.appending(path: host.replacing("/", with: "_") + ".png") }

    /// Sites send pictures of up to 512 points for a place of 16.
    private static func shrink(_ data: Data) -> Data? {
        guard let image = NSImage(data: data), image.size.width > 0,
              let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                           isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
        return small.representation(using: .png, properties: [:])
    }
}
