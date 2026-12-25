import AppKit
import ScreenCaptureKit

struct Frame {
    let time: Double
    let look: [UInt8]
}

/// Films this app's own window at 60 frames a second, which needs no permission, and keeps a tiny version of each frame.
final class Recorder: NSObject, SCStreamOutput, @unchecked Sendable {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "recorder")
    private var frames: [Frame] = []
    private let crop: CGRect

    /// `crop` is the part to keep, in points from the window's top left corner.
    init(crop: CGRect) { self.crop = crop }

    @MainActor func start(_ window: NSWindow) async throws {
        let content = try await SCShareableContent.currentProcess
        guard let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { throw CocoaError(.featureUnsupported) }
        let c = SCStreamConfiguration()
        c.width = Int(window.frame.width)
        c.height = Int(window.frame.height)
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        c.queueDepth = 8
        stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target), configuration: c, delegate: nil)
        try stream!.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream!.startCapture()
    }
    func stop() async { try? await stream?.stopCapture() }
    func take() -> [Frame] { queue.sync { defer { frames = [] }; return frames } }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue, let pixels = buffer.imageBuffer else { return }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        var look = Picture.average(base, rowBytes: CVPixelBufferGetBytesPerRow(pixels), x: Int(crop.minX), y: Int(crop.minY),
                                   width: Int(crop.width), height: Int(crop.height))
        for i in stride(from: 0, to: look.count, by: 4) { look.swapAt(i, i + 2) } // the camera gives blue first
        frames.append(Frame(time: buffer.presentationTimeStamp.seconds, look: look))
    }
}
