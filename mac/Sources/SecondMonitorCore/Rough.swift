import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension TilePacker {
    /// Small JPEG pieces, made on all cores in a few ms: a whole screen of text
    /// is under half the size of what `pack` makes for browsers without video.
    /// Readable, not pretty, and exact pixels follow.
    static func rough(_ buffer: CVPixelBuffer, _ rects: [TileRect], quality: Double = 0.3) -> [Data] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard !rects.isEmpty, let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var out = [Data](repeating: Data(), count: rects.count)
        out.withUnsafeMutableBufferPointer { p in
            let slots = UncheckedBox(p), from = UncheckedBox(base)
            DispatchQueue.concurrentPerform(iterations: rects.count) { i in
                let r = rects[i], made = NSMutableData()
                guard let c = CGContext(data: from.value + r.y * stride + r.x * 4, width: r.w, height: r.h,
                                        bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                      let image = c.makeImage(),
                      let to = CGImageDestinationCreateWithData(made, UTType.jpeg.identifier as CFString, 1, nil) else { return }
                CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                CGImageDestinationFinalize(to)
                slots.value[i] = made as Data
            }
        }
        return out
    }
}
