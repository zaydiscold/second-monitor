import AppKit

/// Follows the pointer. It travels apart from the picture, so moving it
/// costs a few bytes and never waits for a video frame.
final class CursorWatcher {
    struct Shape: Equatable { let png: Data; let hot: CGPoint; let size: CGSize }

    private var timer: DispatchSourceTimer?
    private var last: (CGPoint, Bool)?
    private var shape: Shape?
    private var tick = 0
    var onMove: ((CGPoint, Bool) -> Void)?   // 0...1 across the screen, and whether it is there
    var onShape: ((Shape) -> Void)?          // sizes in points

    func start(bounds: @escaping () -> CGRect, queue: DispatchQueue) {
        stop()
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .microseconds(8333), leeway: .microseconds(500))
        t.setEventHandler { [weak self] in self?.look(bounds()) }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        timer = nil
        last = nil
        DispatchQueue.main.async { self.shape = nil }  // only touched there
    }

    private func look(_ b: CGRect) {
        guard let p = CGEvent(source: nil)?.location, b.width > 0 else { return }
        let inside = b.contains(p)
        let at = CGPoint(x: (p.x - b.minX) / b.width, y: (p.y - b.minY) / b.height)
        if inside != last?.1 || inside && at != last?.0 {
            last = (at, inside)
            onMove?(at, inside)
        }
        tick += 1
        guard inside, tick % 6 == 0 else { return }  // 20 times a second
        DispatchQueue.main.async { [weak self] in
            guard let c = NSCursor.currentSystem, let now = Self.read(c) else { return }
            guard let self, now != self.shape else { return }
            self.shape = now
            self.onShape?(now)
        }
    }

    static func read(_ c: NSCursor) -> Shape? {
        let size = c.image.size
        guard size.width > 0, size.width <= 256, size.height <= 256 else { return nil }
        // two pixels per point, so it stays crisp on a scaled screen
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                                         pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        c.image.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return Shape(png: png, hot: c.hotSpot, size: size)
    }
}
