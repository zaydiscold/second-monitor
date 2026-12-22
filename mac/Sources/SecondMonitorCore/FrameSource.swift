import AppKit
import CoreMedia
import ScreenCaptureKit

/// A captured picture. `dirty` is in output pixels; nil means everything.
public struct Frame {
    public let buffer: CVPixelBuffer
    public let time: Double      // when it appeared, on the `Clock` below
    public let dirty: [CGRect]?
    public init(buffer: CVPixelBuffer, time: Double, dirty: [CGRect]?) {
        self.buffer = buffer; self.time = time; self.dirty = dirty
    }
}

/// Milliseconds since boot, the time base of everything we measure.
public enum Clock {
    public static var now: Double { ms(mach_absolute_time()) }
    private static let base: Double = {
        var i = mach_timebase_info_data_t()
        mach_timebase_info(&i)
        return Double(i.numer) / Double(i.denom) / 1_000_000
    }()
    public static func ms(_ host: UInt64) -> Double { Double(host) * base }
}

public protocol FrameSource: AnyObject {
    /// Frames arrive on `queue`.
    func start(screen: VirtualScreen?, shape: ScreenShape, queue: DispatchQueue,
               onFrame: @escaping (Frame) -> Void,
               onStop: @escaping (String) -> Void)
    func stop()
}

public final class ScreenSource: NSObject, FrameSource, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var generation = 0
    private var onFrame: ((Frame) -> Void)?
    private var onStop: ((String) -> Void)?
    private var queue = DispatchQueue.main

    public override init() {}

    public func start(screen: VirtualScreen?, shape: ScreenShape, queue: DispatchQueue,
                      onFrame: @escaping (Frame) -> Void, onStop: @escaping (String) -> Void) {
        stop()
        self.onFrame = onFrame
        self.onStop = onStop
        self.queue = queue
        let mine = generation
        let id = screen?.id ?? CGMainDisplayID()
        Task {
            do {
                let display = try await Self.find(id)
                let config = SCStreamConfiguration()
                config.width = shape.pixelsWide
                config.height = shape.pixelsHigh
                config.minimumFrameInterval = .zero  // the screen's own rate; asking for that number drops some
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.sRGB
                config.queueDepth = 6
                config.showsCursor = false  // sent by itself, see CursorWatcher
                config.scalesToFit = true
                config.preservesAspectRatio = false  // or rounding leaves a dark edge
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                queue.sync { if mine == self.generation { self.stream = stream } }
                try await stream.startCapture()
                let stale = queue.sync { mine != self.generation }
                if stale { try? await stream.stopCapture() }
            } catch {
                queue.async {
                    guard mine == self.generation else { return }
                    self.onStop?(error.localizedDescription)
                }
            }
        }
    }

    private static func find(_ id: CGDirectDisplayID) async throws -> SCDisplay {
        for _ in 0..<30 {  // a new screen takes a moment to be listed
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false)
            if let d = content.displays.first(where: { $0.displayID == id }) { return d }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw ScreenError("macOS does not offer the extra screen for capture")
    }

    public func stop() {
        generation += 1
        let old = stream
        stream = nil
        if let old { Task { try? await old.stopCapture() } }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                       of type: SCStreamOutputType) {
        guard stream === self.stream, let buffer = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete
        else { return }
        let shown = (info[.displayTime] as? UInt64).map(Clock.ms) ?? Clock.now
        let dirty = (info[.dirtyRects] as? [Any])?.compactMap { item -> CGRect? in
            if let r = item as? CGRect { return r }
            return CGRect(dictionaryRepresentation: item as! CFDictionary)
        }
        onFrame?(Frame(buffer: buffer, time: min(shown, Clock.now), dirty: dirty))
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async {
            guard stream === self.stream else { return }
            self.stream = nil
            self.onStop?(error.localizedDescription)
        }
    }
}
