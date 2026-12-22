import AppKit
import CVirtualDisplay

public enum Side: String, Codable, CaseIterable, Sendable {
    case left, right, above, below
}

/// What the virtual screen should look like: `points` is the desktop size,
/// `pixels` is what the other computer shows. A browser window can have any
/// size, so pixels are trimmed by a few to make whole points. Text
/// would blur if the picture were stretched to fit.
public struct ScreenShape: Equatable, Sendable {
    public let pixelsWide: Int
    public let pixelsHigh: Int
    public let scale: Double
    public let hz: Int

    public init(pixelsWide: Int, pixelsHigh: Int, scale: Double, hz: Int) {
        let w = min(max(pixelsWide, Self.least.w), 5120), h = min(max(pixelsHigh, Self.least.h), 3200)
        // A small window gets smaller text rather than a desktop too small to use.
        let most = min(3, Double(w) / Double(Self.least.w), Double(h) / Double(Self.least.h))
        let s = min(max(scale, 1), most)
        self.scale = s > 1.01 ? s : 1
        // Even sizes only: video halves the colour resolution.
        pointsWide = Int(Double(w) / self.scale + 0.001) & ~1
        pointsHigh = Int(Double(h) / self.scale + 0.001) & ~1
        self.pixelsWide = Int(Double(pointsWide) * self.scale + 0.001) & ~1
        self.pixelsHigh = Int(Double(pointsHigh) * self.scale + 0.001) & ~1
        // measured by the page, so a little off; an odd value means a busy computer
        self.hz = Self.rates.first { abs($0 - hz) <= max(2, $0 / 30) } ?? (hz > 144 ? 144 : 60)
    }

    static let rates = [60, 75, 90, 100, 120, 144]
    static let least = (w: 640, h: 360)
    public let pointsWide: Int
    public let pointsHigh: Int
    public var retina: Bool { scale > 1 }
}

public struct ScreenError: LocalizedError {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// An extra display made with CGVirtualDisplay. macOS removes it by itself
/// when this process ends, however that happens.
public final class VirtualScreen {
    fileprivate var display: CGVirtualDisplay?
    fileprivate var side = Side.left
    public fileprivate(set) var shape: ScreenShape?
    public var id: CGDirectDisplayID { display?.displayID ?? kCGNullDirectDisplay }
    public var bounds: CGRect { CGDisplayBounds(id) }
    /// macOS remembers windows and settings by serial number, so every screen
    /// keeps its own; tests use others.
    public let serial: UInt32

    public init(serial: UInt32) { self.serial = serial }

    fileprivate func create() throws {
        display = nil
        let d = CGVirtualDisplayDescriptor()
        d.name = serial == 1 ? "Second Monitor" : "Second Monitor \(serial)"
        d.queue = .main
        d.maxPixelsWide = 10240
        d.maxPixelsHigh = 6400
        d.sizeInMillimeters = CGSize(width: 302, height: 189)
        d.vendorID = 0x5A4D
        d.productID = 0x534D
        d.serialNum = serial
        d.redPrimary = CGPoint(x: 0.640, y: 0.330)
        d.greenPrimary = CGPoint(x: 0.300, y: 0.600)
        d.bluePrimary = CGPoint(x: 0.150, y: 0.060)
        d.whitePoint = CGPoint(x: 0.3127, y: 0.3290)
        guard let made = CGVirtualDisplay(descriptor: d) else {
            throw ScreenError("macOS refused to create the extra screen")
        }
        display = made
    }

    fileprivate func sized(_ shape: ScreenShape) -> Bool {
        let b = bounds
        return CGDisplayIsOnline(id) != 0 && CGDisplayIsInMirrorSet(id) == 0
            && CGDisplayCopyDisplayMode(id)?.pixelWidth == (shape.retina ? 2 : 1) * shape.pointsWide
            && Int(b.width) == shape.pointsWide && Int(b.height) == shape.pointsHigh
    }

    /// Right in size and place, and still so a moment later.
    fileprivate func settled(_ shape: ScreenShape, at place: CGPoint) -> Bool {
        var good = 0
        for _ in 0..<12 {
            let there = sized(shape) && abs(bounds.minX - place.x) <= 1 && abs(bounds.minY - place.y) <= 1
            good = there ? good + 1 : 0
            if good == 4 { return true }
            usleep(25_000)
        }
        return false
    }

    fileprivate func mode(_ shape: ScreenShape) -> CGDisplayMode? {
        let all = CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode] ?? []
        return all.first { $0.width == shape.pointsWide && $0.height == shape.pointsHigh
            && $0.pixelWidth == (shape.retina ? 2 : 1) * shape.pointsWide }
    }
}

/// All extra screens and where they stand around the real ones. macOS
/// arranges every display at once, so changes go through here, one at a time.
public final class Wall {
    private var screens: [VirtualScreen] = []   // by serial: the first stands nearest

    public init() {}

    /// Create or resize a screen and wait until macOS really uses it.
    public func apply(_ screen: VirtualScreen, _ shape: ScreenShape, side: Side) throws {
        if screen.display == nil { try screen.create() }
        screen.side = side
        if !screens.contains(where: { $0 === screen }) {
            screens.append(screen)
            screens.sort { $0.serial < $1.serial }
        }
        let before = screen.shape
        screen.shape = shape
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = shape.retina ? 1 : 0
        settings.modes = [CGVirtualDisplayMode(width: UInt32(shape.pointsWide),
                                               height: UInt32(shape.pointsHigh),
                                               refreshRate: Double(shape.hz))]
        // The first request sometimes lands in another size, or as a mirror of
        // the main screen, and a place chosen for the wrong size overlaps it.
        // So look at what we really got, and ask again until all of it is right.
        for attempt in 0..<8 {
            if attempt == 3 { try screen.create() }  // stuck in an old mode: start afresh
            guard screen.display!.apply(settings) else {
                screen.shape = before
                throw ScreenError("macOS refused a \(shape.pointsWide)×\(shape.pointsHigh) screen")
            }
            for _ in 0..<6 where screen.settled(shape, at: arrange(for: screen)) { return }
            usleep(useconds_t(100_000 * (attempt + 1)))
        }
        // The right size in another place is still a usable screen.
        guard screen.sized(shape) else {
            screen.shape = nil
            throw ScreenError("The extra screen did not reach \(shape.pointsWide)×\(shape.pointsHigh)")
        }
    }

    public func move(_ screen: VirtualScreen, to side: Side) {
        screen.side = side
        if screen.shape != nil { arrange() }
    }

    public func remove(_ screen: VirtualScreen) {
        screens.removeAll { $0 === screen }
        screen.display = nil
        screen.shape = nil
        if !screens.isEmpty { arrange() }
    }

    public func removeAll() { screens.forEach { $0.display = nil; $0.shape = nil }; screens = [] }

    /// Put every screen in its place, and `changed` in its mode too. Returns its place.
    @discardableResult
    private func arrange(for changed: VirtualScreen? = nil) -> CGPoint {
        let mine = screens.filter { $0.display != nil && $0.shape != nil }
        let places = Self.places(main: CGDisplayBounds(CGMainDisplayID()), others: real(), mine: mine.map {
            ($0.side, CGSize(width: $0.shape!.pointsWide, height: $0.shape!.pointsHigh))
        })
        let place = mine.firstIndex { $0 === changed }.map { places[$0] } ?? .zero
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return place }
        for (s, p) in zip(mine, places) {
            if s === changed {
                // Ask for the mode by name: macOS likes to come up in another
                // one, and then judges the place by that one's size.
                if let mode = s.mode(s.shape!) { CGConfigureDisplayWithDisplayMode(config, s.id, mode, nil) }
                // Never a mirror: that would change the main screen's resolution.
                CGConfigureDisplayMirrorOfDisplay(config, s.id, kCGNullDirectDisplay)
            }
            CGConfigureDisplayOrigin(config, s.id, Int32(p.x), Int32(p.y))
        }
        CGCompleteDisplayConfiguration(config, .forSession)
        return place
    }

    private func real() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var n: UInt32 = 0
        CGGetActiveDisplayList(32, &ids, &n)
        return ids.prefix(Int(n)).filter { id in !screens.contains { $0.id == id } }.map(CGDisplayBounds)
    }

    /// Each centred on the main screen, on its side, against whatever stands
    /// there already: real displays first, then ours in turn.
    static func places(main: CGRect, others: [CGRect], mine: [(side: Side, size: CGSize)]) -> [CGPoint] {
        var taken = others + [main]
        var places = [CGPoint](repeating: .zero, count: mine.count)
        for side in [Side.left, .right, .above, .below] {
            for (i, m) in mine.enumerated() where m.side == side {
                var r = CGRect(origin: .zero, size: m.size)
                if side == .left || side == .right {
                    r.origin.y = (main.midY - m.size.height / 2).rounded()
                    let next = taken.filter { $0.minY < r.maxY && $0.maxY > r.minY }
                    r.origin.x = side == .left ? next.map(\.minX).min()! - m.size.width : next.map(\.maxX).max()!
                } else {
                    r.origin.x = (main.midX - m.size.width / 2).rounded()
                    let next = taken.filter { $0.minX < r.maxX && $0.maxX > r.minX }
                    r.origin.y = side == .above ? next.map(\.minY).min()! - m.size.height : next.map(\.maxY).max()!
                }
                places[i] = r.origin
                taken.append(r)
            }
        }
        return places
    }
}
