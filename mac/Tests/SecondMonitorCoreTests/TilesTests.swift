import XCTest
@testable import SecondMonitorCore

final class TilesTests: XCTestCase {
    /// Every kind of content, on all cores at once, through the packer the app uses.
    func testExactPiecesFromManyThreads() throws {
        let stride = 640 * 4, height = 128
        let screen = UnsafeMutablePointer<UInt8>.allocate(capacity: stride * height)
        defer { screen.deallocate() }
        for y in 0..<height { for x in 0..<640 {
            let noisy = x > 400, text = (x * 7 + y * 13) % 11 == 0
            for c in 0..<4 { screen[y * stride + x * 4 + c] = noisy ? .random(in: 0...255) : text ? 30 : 240 }
        } }
        let from = UncheckedBox(UnsafeMutableRawPointer(screen)), wrong = UncheckedBox(NSLock())
        nonisolated(unsafe) var bad = 0
        DispatchQueue.concurrentPerform(iterations: 2000) { i in
            var rng = SplitMix(seed: UInt64(i))
            let w = Int.random(in: 1...512, using: &rng), h = Int.random(in: 1...64, using: &rng)
            let x = Int.random(in: 0...640 - w, using: &rng), y = Int.random(in: 0...height - h, using: &rng)
            let at = from.value + y * stride + x * 4
            let z = TilePacker.exact(at, stride, TileRect(x: x, y: y, w: w, h: h))
            let back = (try? (z as NSData).decompressed(using: .zlib) as Data).map { [UInt8]($0) } ?? []
            var ok = back.count == w * h * 4
            for row in 0..<h where ok { for col in 0..<w {
                let p = at + row * stride + col * 4, q = (row * w + col) * 4
                let b = p.load(as: UInt8.self), g = (p + 1).load(as: UInt8.self), r = (p + 2).load(as: UInt8.self)
                if back[q] != r || back[q + 1] != g || back[q + 2] != b || back[q + 3] != 255 { ok = false }
            } }
            if !ok { wrong.value.withLock { bad += 1 } }
        }
        XCTAssertEqual(bad, 0)
    }
}

/// Random numbers that repeat, so a failure can be found again.
private struct SplitMix: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
