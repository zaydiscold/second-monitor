// Runs the engine with a drawn test picture instead of the screen, so speed
// and exactness can be measured without screen recording permission.
//   smbench PORT FOLDER WIDTH HEIGHT HZ SCENE SECONDS [plain] [trace]
// `trace` writes trace.json: when each picture was drawn and shown.
import AppKit
import CoreVideo
import SecondMonitorCore

final class Pattern: FrameSource {
    let scene: String
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var n = 0
    var running = true
    private(set) var last: CVPixelBuffer?
    private var canvas: CGContext?
    /// Pictures are drawn apart from the engine, as macOS does.
    private let easel = DispatchQueue(label: "smbench.draw", qos: .userInteractive)
    private(set) var drawn: [Double] = []

    init(scene: String) { self.scene = scene }

    func start(screen: VirtualScreen?, shape: ScreenShape, queue: DispatchQueue,
               onFrame: @escaping (Frame) -> Void, onStop: @escaping (String) -> Void) {
        stop()
        drawn = []
        let w = shape.pixelsWide, h = shape.pixelsHigh
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        canvas = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)
        CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
            kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pool)
        n = 0
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: easel)
        t.schedule(deadline: .now(), repeating: 1.0 / Double(shape.hz))
        t.setEventHandler { [weak self] in
            guard let self, let c = self.canvas, let pool = self.pool else { return }
            guard self.running || self.n == 0, let dirty = self.draw(c, w, h) else { self.n += 1; return }
            self.n += 1
            var b: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
            CVPixelBufferLockBaseAddress(b!, [])
            let to = CVPixelBufferGetBaseAddress(b!)!, step = CVPixelBufferGetBytesPerRow(b!)
            for y in 0..<h { memcpy(to + y * step, c.data! + y * w * 4, w * 4) }
            CVPixelBufferUnlockBaseAddress(b!, [])
            let f = Frame(buffer: b!, time: Clock.now, dirty: self.n == 1 ? nil : dirty)
            queue.async {
                self.last = b
                self.drawn.append(f.time)
                onFrame(f)
            }
        }
        t.resume()
        timer = t
    }

    func stop() { timer?.cancel(); timer = nil; easel.sync {} }

    /// Nothing new is drawn once this returns. Not from the engine's queue.
    func freeze() { easel.sync { running = false } }

    /// Made once: thousands of new fonts a second now and then fail on a busy Mac.
    private static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static let inks: [[NSAttributedString.Key: Any]] = [NSColor.black, .systemRed, .systemBlue, .darkGray].map {
        [.font: font, .foregroundColor: $0]
    }

    /// Returns what changed, top left based, or nil for nothing.
    private func draw(_ c: CGContext, _ w: Int, _ h: Int) -> [CGRect]? {
        func text(_ s: String, _ x: Int, _ y: Int, _ color: Int = 0) {
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            (s as NSString).draw(at: NSPoint(x: x, y: h - y - 18), withAttributes: Self.inks[color])
        }
        func page(_ from: Int) {
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            for line in 0..<h / 20 {
                let k = line + from
                text(String(repeating: "\(k * 7919 % 10007) let value = source[\(k)] // the quick brown fox ", count: w / 380 + 1), 10,
                     line * 20, k % 4)
            }
        }
        if n == 0 { page(0); return [CGRect(x: 0, y: 0, width: w, height: h)] }
        switch scene {
        case "idle": return nil
        case "work" where n % 120 == 0:  // a new page, typing, a bit of scrolling, typing
            page(n * 37)
            return [CGRect(x: 0, y: 0, width: w, height: h)]
        case "work" where (50..<80).contains(n % 120):
            page(n / 120 * 120 * 37 + n % 120 - 49)
            return [CGRect(x: 0, y: 0, width: w, height: h)]
        case "typing", "work":
            guard n % 5 == 0 else { return nil }
            let i = n / 5, x = 40 + i % 80 * 8, y = 300 + i / 80 % 10 * 20
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: x, y: h - y - 18, width: 10, height: 18))
            text(String(UnicodeScalar(UInt8(97 + i % 26))), x, y)
            return [CGRect(x: x, y: y, width: 10, height: 18)]
        case "flip":  // another window or page now and then, still in between
            guard n % 40 == 0 else { return nil }
            page(n * 37)
            return [CGRect(x: 0, y: 0, width: w, height: h)]
        case "scroll": page(n); return [CGRect(x: 0, y: 0, width: w, height: h)]
        default:  // video: moving colour in a 1280x720 window
            let r = CGRect(x: 200, y: 200, width: min(1280, w - 200), height: min(720, h - 200))
            let flip = CGRect(x: r.minX, y: CGFloat(h) - r.maxY, width: r.width, height: r.height)
            c.saveGState(); c.clip(to: flip)
            let t = Double(n) / 30
            let g = CGGradient(colorsSpace: nil, colors: [CGColor(red: 0.5 + 0.5 * sin(t), green: 0.3, blue: 0.7, alpha: 1),
                CGColor(red: 0.1, green: 0.5 + 0.5 * cos(t), blue: 0.2, alpha: 1)] as CFArray, locations: nil)!
            c.drawLinearGradient(g, start: flip.origin, end: CGPoint(x: flip.maxX, y: flip.maxY), options: [])
            for k in 0..<40 {
                let a = t + Double(k) * 0.6
                c.setFillColor(CGColor(red: Double(k % 5) / 5, green: Double(k % 7) / 7, blue: Double(k % 3) / 3, alpha: 1))
                c.fillEllipse(in: CGRect(x: flip.midX + 500 * cos(a * 0.7), y: flip.midY + 280 * sin(a), width: 60, height: 60))
            }
            c.restoreGState()
            return [r]
        }
    }
}

let a = CommandLine.arguments
guard a.count >= 8 else { print("smbench PORT FOLDER WIDTH HEIGHT HZ SCENE SECONDS"); exit(2) }
let store = try Store(folder: URL(fileURLWithPath: a[2]))
if a.contains("plain") { var s = store.load(); s.plain = true; store.save(s) }
var sources: [Pattern] = []
let engine = Engine(store: store, source: { sources.append(Pattern(scene: a[6])); return sources.last! }, virtualScreen: false, autoApprove: !a.contains("pair"))
setvbuf(stdout, nil, _IOLBF, 0)
var seen = false
engine.onStatus = { s in
    if let p = s.problem ?? s.viewers.compactMap(\.problem).first { print("problem", p) }
    if !s.viewers.isEmpty, !seen, !a.contains("many") {
        seen = true
        DispatchQueue.main.async { measure(engine.viewers[0], sources[0]) }
    }
}
func measure(_ v: Viewer, _ source: Pattern) {
        var trips: [Viewer.Trip] = []
        if a.contains("trace") { v.queue.sync { v.onTrip = { trips.append($0) } } }
        // the first second is start-up; report it apart from the steady state
        var first = 0.0
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { first = v.queue.sync { v.resetHistory() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(a[7])!) {
            source.freeze()
            v.queue.sync {}   // the last one is in
            let from = Clock.now
            Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
                let ok = v.settled
                guard ok || Clock.now - from > 5000 else { return }
                // the picture as the browser should have it, for comparison
                let b = v.queue.sync { source.last! }
                CVPixelBufferLockBaseAddress(b, .readOnly)
                let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
                var raw = Data(capacity: w * h * 4)
                for y in 0..<h { raw.append(Data(bytes: CVPixelBufferGetBaseAddress(b)! + y * CVPixelBufferGetBytesPerRow(b), count: w * 4)) }
                try! raw.write(to: store.folder.appendingPathComponent("want.bgra"))
                let d = v.queue.sync { v.history.sorted() }, t = v.queue.sync { v.totals }
                func p(_ q: Double) -> Double { d.isEmpty ? -1 : (d[min(d.count - 1, Int(q * Double(d.count)))] * 10).rounded() / 10 }
                if a.contains("trace") {
                    let all: [String: Any] = v.queue.sync { ["wall": Date().timeIntervalSince1970 * 1000 - Clock.now, "drawn": source.drawn,
                        "trips": trips.map { [$0.newest, $0.sent, $0.got, $0.shown, Double($0.bytes), $0.refine ? 1 : 0, $0.video ? 1 : 0] }] }
                    try! JSONSerialization.data(withJSONObject: all).write(to: store.folder.appendingPathComponent("trace.json"))
                }
                print("RESULT scene=\(a[6]) updates=\(d.count) p50=\(p(0.5)) p95=\(p(0.95)) p99=\(p(0.99)) max=\(p(1)) "
                    + "video=\(t.video) exact=\(t.exact) refine=\(t.refine) skipped=\(t.skipped) bridged=\(t.bridged) "
                    + "startup-max=\(Int(first)) MB=\((Double(t.bytes) / 1e5).rounded() / 10) settled=\(ok) after=\(Int(Clock.now - from))ms")
                print("READY")
                Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { _ in engine.stop(); exit(0) }
                RunLoop.main.run()
            }
        }
}
if a.contains("many") {  // several screens at once: how each one did, after two seconds to start
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { engine.viewers.forEach { v in v.queue.sync { _ = v.resetHistory() } } }
    DispatchQueue.main.asyncAfter(deadline: .now() + Double(a[7])!) {
        for (i, v) in engine.viewers.enumerated() {
            let d = v.queue.sync { v.history.sorted() }
            print("SCREEN \(i + 1) updates=\(d.count) p50=\(d.isEmpty ? -1 : Int(d[d.count / 2])) p95=\(d.isEmpty ? -1 : Int(d[d.count * 95 / 100]))")
        }
        engine.stop(); exit(0)
    }
}
if a.contains("pair") {  // answer requests from stdin
    DispatchQueue.global().async {
        while let l = readLine() {
            if l == "quit" { engine.stop(); usleep(200_000); exit(0) }
            l == "forget" ? engine.forgetAll() : engine.answer(l == "allow") }
        exit(0)
    }
}
engine.start(port: UInt16(a[1])!)
print("listening")
RunLoop.main.run()
