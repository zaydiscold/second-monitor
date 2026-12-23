import Accelerate
import CBloodTiles
import Compression
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct TileRect: Equatable { var x, y, w, h: Int }

/// The screen as a grid of squares. Both sides track changes by square.
struct Grid: Equatable {
    static let size = 64
    let width, height, cols, rows: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        cols = (width + Self.size - 1) / Self.size
        rows = (height + Self.size - 1) / Self.size
    }

    var count: Int { cols * rows }

    /// Squares touched by a rectangle, with a pixel to spare for scaling blur.
    func tiles(in r: CGRect) -> [Int] {
        let s = CGFloat(Self.size)
        let x0 = max(0, Int(((r.minX - 1) / s).rounded(.down)))
        let y0 = max(0, Int(((r.minY - 1) / s).rounded(.down)))
        let x1 = min(cols - 1, Int(((r.maxX + 1) / s).rounded(.down)))
        let y1 = min(rows - 1, Int(((r.maxY + 1) / s).rounded(.down)))
        guard x0 <= x1, y0 <= y1 else { return [] }
        return (y0...y1).flatMap { y in (x0...x1).map { y * cols + $0 } }
    }

    /// Cover the marked squares with rectangles, joined sideways up to `wide`
    /// squares, and downwards when they line up and `tall` allows it.
    func rects(_ marked: [Bool], wide: Int = .max, tall: Int = .max) -> [TileRect] {
        var done: [TileRect] = []
        var open: [Int: Int] = [:]  // x << 20 | w -> index in done
        for row in 0..<rows {
            var next: [Int: Int] = [:]
            var c = 0
            while c < cols {
                guard marked[row * cols + c] else { c += 1; continue }
                let from = c
                while c < cols, marked[row * cols + c], c - from < wide { c += 1 }
                let x = from * Self.size, w = min(c * Self.size, width) - x
                let y = row * Self.size, h = min(Self.size, height - y)
                let id = x << 20 | w
                if let i = open[id], (y + h - done[i].y + Self.size - 1) / Self.size <= tall {
                    done[i].h += h
                    next[id] = i
                } else {
                    done.append(TileRect(x: x, y: y, w: w, h: h))
                    next[id] = done.count - 1
                }
            }
            open = next
        }
        return done
    }

    func indexes(_ r: TileRect) -> [Int] {
        let s = Self.size
        return (r.y / s...(r.y + r.h - 1) / s).flatMap { y in
            (r.x / s...(r.x + r.w - 1) / s).map { y * cols + $0 }
        }
    }
}

enum TilePacker {
    enum Codec: UInt8 { case exact = 0, jpeg = 1 }

    /// Compress rectangles of a picture on all cores.
    static func pack(_ buffer: CVPixelBuffer, _ rects: [TileRect], codec: Codec) -> [Data] {
        guard !rects.isEmpty else { return [] }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var out = [Data](repeating: Data(), count: rects.count)
        out.withUnsafeMutableBufferPointer { p in
            let slots = UncheckedBox(p)
            let from = UncheckedBox(base)
            DispatchQueue.concurrentPerform(iterations: rects.count) { i in
                let r = rects[i]
                let at = from.value + r.y * stride + r.x * 4
                slots.value[i] = codec == .exact ? exact(at, stride, r) : jpeg(at, stride, r)
            }
        }
        return out
    }

    /// Raw deflate of R,G,B,255, which is what a browser canvas takes.
    static func exact(_ at: UnsafeMutableRawPointer, _ stride: Int, _ r: TileRect) -> Data {
        #if BLOOD
        if !plain, let z = blood(at, stride, r) { return z }
        #endif
        return apple(at, stride, r)
    }

    #if BLOOD
    /// For comparing the two: SM_PACKER=apple leaves the Blood packer out.
    private static let plain = ProcessInfo.processInfo.environment["SM_PACKER"] == "apple"
    private static let scratch = 1 << 20

    /// The packer in blood/tiles. It knows a tile is rows of pixels.
    static func blood(_ at: UnsafeMutableRawPointer, _ stride: Int, _ r: TileRect) -> Data? {
        let size = r.w * r.h * 4, room = size + size / 100 + 256
        let work = Workspace.mine(scratch + room)
        let n = Int(sm_pack(at.assumingMemoryBound(to: UInt8.self), stride * (r.h - 1) + r.w * 4,
                            UInt64(stride), UInt64(r.w), UInt64(r.h),
                            work, scratch, work + scratch, room))
        return n > 0 && n <= room ? Data(bytes: work + scratch, count: n) : nil
    }

    /// Memory each thread keeps, so packing a tile allocates nothing but its result.
    private final class Workspace {
        private static let key = "dev.zaydk.SecondMonitor.tiles"
        private var room = 0
        private var base = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        deinit { base.deallocate() }

        static func mine(_ need: Int) -> UnsafeMutablePointer<UInt8> {
            let all = Thread.current.threadDictionary
            let w = all[key] as? Workspace ?? Workspace()
            if w.room < need {
                w.base.deallocate()
                w.base = .allocate(capacity: need)
                w.room = need
                all[key] = w
            }
            return w.base
        }
    }
    #endif

    static func apple(_ at: UnsafeMutableRawPointer, _ stride: Int, _ r: TileRect) -> Data {
        let size = r.w * r.h * 4
        let raw = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { raw.deallocate() }
        var src = vImage_Buffer(data: at, height: vImagePixelCount(r.h),
                                width: vImagePixelCount(r.w), rowBytes: stride)
        var dst = vImage_Buffer(data: raw, height: vImagePixelCount(r.h),
                                width: vImagePixelCount(r.w), rowBytes: r.w * 4)
        let order: [UInt8] = [2, 1, 0, 3]
        let opaque: [UInt8] = [0, 0, 0, 255]
        vImagePermuteChannelsWithMaskedInsert_ARGB8888(&src, &dst, order, 0b0001, opaque, vImage_Flags(kvImageDoNotTile))
        let room = size + size / 100 + 256
        let packed = UnsafeMutablePointer<UInt8>.allocate(capacity: room)
        defer { packed.deallocate() }
        let n = compression_encode_buffer(packed, room, raw, size, nil, COMPRESSION_ZLIB)
        return Data(bytes: packed, count: n)
    }

    private static func jpeg(_ at: UnsafeMutableRawPointer, _ stride: Int, _ r: TileRect) -> Data {
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: at, width: r.w, height: r.h, bitsPerComponent: 8,
                                  bytesPerRow: stride, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: info),
              let image = ctx.makeImage() else { return Data() }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
        else { return Data() }
        CGImageDestinationAddImage(dest, image,
                                   [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}

struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
