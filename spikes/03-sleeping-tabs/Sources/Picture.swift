import AppKit
import UniformTypeIdentifiers
import WebKit

/// The last look of a page.
@MainActor final class Picture {
    /// Memory the screen can use as it is, about 14 MB. An ordinary image is converted at the moment it is first
    /// shown, which takes one to three frames.
    private var surface: IOSurface?
    /// About 0.5 MB, kept instead of the surface for tabs that were not used lately.
    private var packed: Data?
    private let thumb: [UInt8]
    private(set) var lastDifference = 255.0

    private init(_ surface: IOSurface, _ thumb: [UInt8]) { (self.surface, self.thumb) = (surface, thumb) }

    var isPacked: Bool { surface == nil }
    var bytes: Int { surface?.allocationSize ?? packed?.count ?? 0 }

    /// Ready to show. Unpacks on the spot if nobody did it before.
    var contents: IOSurface? {
        if surface == nil { surface = packed.flatMap(Self.unpack).flatMap(Self.surface) }
        return surface
    }

    func pack() async {
        guard let from = surface else { return }
        let data: Data?
        if let packed { data = packed } else { data = await Task.detached { Self.image(from).flatMap { Self.pack($0, as: .jpeg, quality: 0.8) } }.value }
        if let data { (packed, surface) = (data, nil) }
    }
    func unpack() async {
        guard surface == nil, let packed else { return }
        let made = await Task.detached { Self.unpack(packed).flatMap(Self.surface) }.value
        surface = surface ?? made
    }

    nonisolated private static func image(_ s: IOSurface) -> CGImage? {
        s.lock(options: .readOnly, seed: nil)
        defer { s.unlock(options: .readOnly, seed: nil) }
        let space = IOSurfaceCopyValue(s, kIOSurfaceColorSpace).flatMap { CGColorSpace(propertyListPlist: $0) } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return CGContext(data: s.baseAddress, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow, space: space,
                         bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
    }

    static func prepare(_ image: CGImage) async -> Picture? {
        let parts = await Task.detached { Self.surface(image).map { ($0, Self.thumb(image)) } }.value
        return parts.map { Picture($0.0, $0.1) }
    }

    nonisolated static func surface(_ image: CGImage) -> IOSurface? {
        let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let s = IOSurface(properties: [.width: image.width, .height: image.height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA])
        else { return nil }
        s.lock(options: [], seed: nil)
        defer { s.unlock(options: [], seed: nil) }
        guard let c = CGContext(data: s.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        if let list = space.copyPropertyList() { IOSurfaceSetValue(s, kIOSurfaceColorSpace, list) }
        return s
    }

    static func take(of view: WKWebView, width: Int? = nil) async -> CGImage? {
        let c = WKSnapshotConfiguration()
        c.afterScreenUpdates = false
        if let width { c.snapshotWidth = NSNumber(value: width) }
        return try? await view.takeSnapshot(configuration: c).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// Compares very small versions, so text that moved a little does not matter. A page with a different advert
    /// never matches, so a page that has stopped changing is good enough too.
    func compare(_ view: WKWebView) async -> (matches: Bool, unchanged: Bool) {
        guard let now = await Self.take(of: view, width: 160).map(Self.thumb) else { return (false, false) }
        defer { last = now }
        lastDifference = Self.difference(thumb, now)
        return (lastDifference < 6, last.map { Self.difference($0, now) < 0.5 } ?? false)
    }
    private var last: [UInt8]?

    nonisolated static let grid = (width: 32, height: 20)

    /// 32 by 20 averages: red, green, blue and an unused byte.
    nonisolated static func thumb(_ image: CGImage) -> [UInt8] {
        let (w, h) = (grid.width * 8, grid.height * 8)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { p in
            let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.interpolationQuality = .medium
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return average(px, rowBytes: w * 4, x: 0, y: 0, width: w, height: h)
    }
    nonisolated static func average(_ px: UnsafePointer<UInt8>, rowBytes: Int, x: Int, y: Int, width: Int, height: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: grid.width * grid.height * 4)
        let (cw, ch) = (width / grid.width, height / grid.height)
        for gy in 0..<grid.height {
            for gx in 0..<grid.width {
                for c in 0..<3 {
                    var sum = 0
                    for dy in 0..<ch { for dx in 0..<cw { sum += Int(px[(y + gy * ch + dy) * rowBytes + (x + gx * cw + dx) * 4 + c]) } }
                    out[(gy * grid.width + gx) * 4 + c] = UInt8(sum / (cw * ch))
                }
            }
        }
        return out
    }
    /// Mean difference per colour, 0 to 255.
    nonisolated static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var sum = 0
        for i in a.indices where i % 4 != 3 { sum += abs(Int(a[i]) - Int(b[i])) }
        return Double(sum) / Double(a.count / 4 * 3)
    }
    /// How far the colours are from one flat colour. Near 0 is a blank page.
    nonisolated static func variation(_ a: [UInt8]) -> Double {
        var worst = 0.0
        for c in 0..<3 {
            let v = stride(from: c, to: a.count, by: 4).map { Double(a[$0]) }
            let mean = v.reduce(0, +) / Double(v.count)
            worst = max(worst, (v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(v.count)).squareRoot())
        }
        return worst
    }

    nonisolated static func pack(_ image: CGImage, as type: UTType, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(d) ? data as Data : nil
    }
    nonisolated static func unpack(_ data: Data) -> CGImage? {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

/// Holds pages. The top one is seen; a page put at the bottom is hidden by it but still counts as visible,
/// so WebKit paints it. That is how a page wakes, or is photographed, without the user seeing it.
@MainActor final class PageArea: NSView {
    private let cover = NSView()
    private var shown: Picture?
    var onTouch: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.corner
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        cover.wantsLayer = true
        cover.layer?.contentsGravity = .topLeft
        cover.layer?.isOpaque = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Look.window.cgColor
        layer?.borderColor = Look.hairline.cgColor
    }

    private func place(_ view: NSView, _ where_: NSWindow.OrderingMode) {
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: where_, relativeTo: nil)
    }

    /// Everything happens in one go, so no frame in between can be empty.
    func show(_ page: NSView?, cover picture: Picture?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let page { place(page, .above) }
        if let picture {
            cover.layer?.contentsScale = window?.backingScaleFactor ?? 2
            if shown !== picture { cover.layer?.contents = picture.contents }
            shown = picture
            place(cover, .above)
        } else { uncover() }
        CATransaction.commit()
    }
    func uncover() {
        shown = nil
        cover.removeFromSuperview()
        cover.layer?.contents = nil
    }
    func hideBehind(_ page: NSView) { if page.superview !== self { place(page, .below) } }

    // The picture swallows clicks, because the page below may not have the same thing in that place yet.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === cover ? self : hit
    }
    override func mouseDown(with event: NSEvent) { onTouch?() }
    override func scrollWheel(with event: NSEvent) { onTouch?() }
}
