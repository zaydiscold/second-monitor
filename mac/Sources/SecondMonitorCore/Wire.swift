import CoreGraphics
import Foundation

/// The binary messages the page understands. Little endian throughout.
enum Wire {
    static func video(id: UInt32, key: Bool, rects: [TileRect], data: Data) -> Data {
        var d = Data(capacity: 8 + rects.count * 8 + data.count)
        d.append(1)
        d.append(key ? 1 : 0)
        d.put(UInt16(rects.count))
        d.put(id)
        rects.forEach { d.put($0) }
        d.append(data)
        return d
    }

    static func tiles(id: UInt32, refine: Bool, codec: TilePacker.Codec, rects: [TileRect], data: [Data]) -> Data {
        var d = Data(capacity: 8 + rects.count * 12 + data.reduce(0) { $0 + $1.count })
        d.append(2)
        d.append((refine ? 1 : 0) | codec.rawValue << 1)
        d.put(UInt16(rects.count))
        d.put(id)
        for (r, z) in zip(rects, data) { d.put(r); d.put(UInt32(z.count)) }
        data.forEach { d.append($0) }
        return d
    }

    static func cursor(_ at: CGPoint, visible: Bool) -> Data {
        var d = Data([3, visible ? 1 : 0, 0, 0])
        d.put(Float(at.x).bitPattern)
        d.put(Float(at.y).bitPattern)
        return d
    }

    static func cursorShape(_ s: CursorWatcher.Shape, scale: CGFloat) -> Data {
        var d = Data([4, 0, 0, 0])
        for v in [s.hot.x, s.hot.y, s.size.width, s.size.height] { d.put(Float(v * scale).bitPattern) }
        d.append(s.png)
        return d
    }
}

private extension Data {
    mutating func put<T: FixedWidthInteger>(_ v: T) {
        Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
    }
    mutating func put(_ r: TileRect) {
        for v in [r.x, r.y, r.w, r.h] { put(UInt16(v)) }
    }
}
