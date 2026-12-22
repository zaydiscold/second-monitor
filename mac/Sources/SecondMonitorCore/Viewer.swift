import AppKit
import CoreVideo
import os

/// What the browser says about itself.
struct Hello: Equatable {
    var w, h: Int
    var display: String
    var dpr: Double
    var hz: Int
    var video: Bool
    var name: String
}

/// One extra screen and the browser that shows it: reads the screen, sends
/// what changes, and adapts to that computer. Has a queue of its own, so
/// a slow one never holds up the others.
public final class Viewer {
    static let still = 120.0                   // ms without change before video is replaced by exact pixels
    static let refineBytes = 220_000...900_000 // about how much of that to send at once
    static let liveBytes = 90_000...360_000    // small changes up to this skip video altogether
    /// Wi-Fi radios doze after a short silence, and the next change then waits
    /// for them to wake. A few bytes this often keep them up. (ms)
    static let beatEvery = Int(ProcessInfo.processInfo.environment["SM_BEAT_MS"] ?? "").map { min(max($0, 10), 1000) } ?? 50
    private static let log = Logger(subsystem: "dev.zaydk.SecondMonitor", category: "speed")

    public let queue: DispatchQueue
    let serial: UInt32
    private let screenQueue: DispatchQueue     // shared: macOS arranges all screens at once
    private let wall: Wall
    private let source: FrameSource
    private let screen: VirtualScreen?
    private let cursor = CursorWatcher()
    private let needsCapture: Bool
    private var side: Side
    private var scales: [String: Double]       // by the other computer's display
    var onScale: ((String, Double) -> Void)?
    var onStatus: ((Status.Viewer) -> Void)?
    private var status: Status.Viewer { didSet { if status != oldValue { onStatus?(status) } } }

    private var peer: Peer?
    private var hello: Hello?
    private var shape: ScreenShape?
    private var epoch = 0            // grows whenever the picture starts over

    // the picture
    private var grid = Grid(width: 64, height: 64)
    private var latest: Frame?
    private var dirty: [Bool] = []
    private var lossy: [Bool] = []
    private var changed: [Double] = []
    private var dirtySince = 0.0
    private var encoder: VideoEncoder?
    private var encoding = false
    private var needKey = true
    private var bigTiles = 0         // frames for which exact pixels are not worth trying
    private var refineTimer: DispatchSourceTimer?
    private var startedAt = 0.0
    private var nudges = 0

    // the connection
    private struct Sent { let id: UInt32; let at: Double; let drawn: Double; let bytes: Int; let refine, alone: Bool }
    private var flight: [Sent] = []
    private var nextID: UInt32 = 1
    private var heard = 0.0
    private var link = Link()
    private var bitrate = 20_000_000
    private var rated = false
    private var lastShown = 0.0      // when they finished a picture, by our clock
    private var holding = false
    private var congested = 0
    private var rateChanged = 0.0
    private var beater: DispatchSourceTimer?
    private var ticker: DispatchSourceTimer?

    // statistics
    private var delays: [Double] = []
    private var bytes = 0, frames = 0, videoFrames = 0
    public private(set) var history: [Double] = []   // delays, for the benchmark
    public private(set) var totals = (bytes: 0, video: 0, exact: 0, refine: 0, skipped: 0)

    init(key: String, serial: UInt32, side: Side, scales: [String: Double], source: FrameSource,
         wall: Wall, screenQueue: DispatchQueue, virtual: Bool) {
        queue = DispatchQueue(label: "second-monitor.viewer.\(serial)", qos: .userInteractive)
        self.serial = serial
        self.side = side
        self.scales = scales
        self.source = source
        self.wall = wall
        self.screenQueue = screenQueue
        needsCapture = source is ScreenSource
        screen = virtual ? VirtualScreen(serial: serial) : nil
        status = Status.Viewer(key: key, name: "", side: side)
    }

    // MARK: who is watching

    func attach(_ p: Peer, _ h: Hello) {
        queue.async { [self] in
            peer = p
            hello = h
            heard = Clock.now
            link = Link()
            bitrate = 20_000_000
            rated = false
            status.name = h.name
            status.connected = true
            startPicture()
            beater?.cancel()
            beater = every(Self.beatEvery) { [weak self] in self?.peer?.post(json: ["t": "hb", "s": Clock.now]) }
            ticker?.cancel()
            ticker = every(1000) { [weak self] in self?.everySecond() }
        }
    }

    private func every(_ ms: Int, _ work: @escaping () -> Void) -> DispatchSourceTimer {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(ms), leeway: .milliseconds(ms / 10))
        t.setEventHandler(handler: work)
        t.resume()
        return t
    }

    /// The browser is gone. The screen stays until `end`, or every window on
    /// it would jump to the main screen and back.
    func detach() {
        queue.async { [self] in
            peer = nil
            beater?.cancel()
            ticker?.cancel()
            endPicture()
            status = Status.Viewer(key: status.key, name: status.name, side: side)
        }
    }

    /// Call after `detach`, for good.
    func end() {
        queue.async { [self] in
            shape = nil
            screenQueue.async { [wall, screen] in if let screen { wall.remove(screen) } }
        }
    }

    func move(to new: Side) {
        queue.async { [self] in
            side = new
            status.side = new
            screenQueue.async { [wall, screen] in if let screen { wall.move(screen, to: new) } }
        }
    }

    func retry() { queue.async { if self.peer != nil { self.startPicture() } } }

    /// `now` is when it arrived; this queue may have been busy since.
    func received(_ kind: String, _ m: [String: Any], hello h: Hello?, now: Double) {
        queue.async { [self] in
            guard peer != nil else { return }
            heard = now
            switch kind {
            case "ack": acked(m, now)
            case "hb":
                if let s = Engine.number(m["s"], 0...1e15), let c = Engine.number(m["c"], 0...1e15) {
                    link.beat(sent: s, theirs: c, now: now)
                }
            case "key": needKey = true; markAll(); pump()
            case "view":
                guard let h else { return }
                let same = latest != nil && wanted(h) == shape && h.video == hello?.video
                hello = h
                if !same { startPicture() }
            case "scale":
                guard let s = Engine.number(m["scale"], 1...3), let hello else { return }
                scales[hello.display] = s
                onScale?(hello.display, s)
                startPicture()
            default: break
            }
        }
    }

    // MARK: the picture

    private func wanted(_ h: Hello) -> ScreenShape {
        ScreenShape(pixelsWide: h.w, pixelsHigh: h.h, scale: scales[h.display] ?? h.dpr, hz: h.hz)
    }

    private func startPicture() {
        guard let hello, peer != nil else { return }
        endPicture()
        if needsCapture && !CGPreflightScreenCaptureAccess() {
            status.needsPermission = true
            peer?.post(json: ["t": "permission"])
            return
        }
        status.needsPermission = false
        let want = wanted(hello), side = side, mine = epoch, fresh = want != shape
        if fresh { peer?.post(json: ["t": "starting"]) }
        screenQueue.async { [self] in
            var problem: String?
            do { if let screen, fresh || screen.shape != want { try wall.apply(screen, want, side: side) } }
            catch { problem = error.localizedDescription }
            queue.async {
                guard mine == self.epoch, self.peer != nil else { return }
                if let problem { return self.failed(problem) }
                self.shape = want
                self.begin(want)
            }
        }
    }

    private func begin(_ s: ScreenShape) {
        grid = Grid(width: s.pixelsWide, height: s.pixelsHigh)
        dirty = Array(repeating: false, count: grid.count)
        lossy = dirty
        changed = Array(repeating: 0, count: grid.count)
        needKey = true
        flight = []
        startedAt = Clock.now
        if hello?.video == true {  // without an encoder it is JPEG, as for old browsers
            encoder = try? VideoEncoder(width: s.pixelsWide, height: s.pixelsHigh, fps: s.hz, bitrate: bitrate, queue: queue)
        }
        peer?.post(json: ["t": "screen", "w": s.pixelsWide, "h": s.pixelsHigh, "tile": Grid.size,
                            "scale": s.scale, "pw": s.pointsWide, "ph": s.pointsHigh, "hz": s.hz])
        status.size = "\(s.pointsWide) × \(s.pointsHigh)"
        status.problem = nil
        let mine = epoch
        source.start(screen: screen, shape: s, queue: queue, onFrame: { [weak self] f in
            guard let self, mine == self.epoch else { return }
            self.took(f)
        }, onStop: { [weak self] why in
            guard let self, mine == self.epoch else { return }
            self.failed(why)
        })
        if let screen {
            let ratio = CGFloat(s.pixelsWide) / CGFloat(s.pointsWide)
            cursor.onMove = { [weak self] p, on in self?.peer?.post(Wire.cursor(p, visible: on)) }
            cursor.onShape = { [weak self] c in
                let d = Wire.cursorShape(c, scale: ratio)
                self?.queue.async { if mine == self?.epoch { self?.peer?.post(d) } }
            }
            cursor.start(bounds: { screen.bounds }, queue: queue)
        }
    }

    private func endPicture() {
        epoch += 1
        source.stop()
        cursor.stop()
        encoder?.stop()
        encoder = nil
        encoding = false
        latest = nil
        refineTimer?.cancel()
        refineTimer = nil
    }

    private func failed(_ why: String) {
        status.problem = why
        peer?.post(json: ["t": "problem", "text": why])
        endPicture()
        let mine = epoch
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, mine == self.epoch, self.peer != nil else { return }
            self.startPicture()
        }
    }

    private func markAll() {
        guard latest != nil else { return }
        for i in dirty.indices { dirty[i] = true }
        dirtySince = Clock.now
    }

    private func took(_ f: Frame) {
        guard CVPixelBufferGetWidth(f.buffer) == grid.width, CVPixelBufferGetHeight(f.buffer) == grid.height else { return }
        let first = latest == nil
        let clean = !dirty.contains(true)
        let hit: [Int]
        if first || f.dirty == nil { hit = Array(0..<grid.count) }
        else { hit = f.dirty!.flatMap(grid.tiles) }
        latest = f
        guard !hit.isEmpty else { return }
        for i in hit { dirty[i] = true; changed[i] = f.time }
        nudges = 0
        if clean { dirtySince = f.time } else { totals.skipped += 1 }
        pump()
    }

    private var rtt: Double { link.rtt }

    private var room: Int { link.room(gap: 1000 / Double(shape?.hz ?? 60)) }

    private func pump() {
        guard let latest, peer != nil, !encoding else { return }
        let count = dirty.lazy.filter { $0 }.count
        guard count > 0 else { return refineSoon() }
        guard flight.count < room else { return }
        if flight.count == 1, !needKey {
            let wait = link.hold(gap: 1000 / Double(shape?.hz ?? 60), began: lastShown, now: Clock.now)
            if wait > 1 {
                guard !holding else { return }
                holding = true
                let mine = epoch
                return queue.asyncAfter(deadline: .now() + wait / 1000) { [weak self] in
                    self?.holding = false
                    if mine == self?.epoch { self?.pump() }
                }
            }
        }

        // typing, a blinking caret, a hover: exact pixels right away
        if !needKey, bigTiles == 0, count <= max(24, grid.count / 10) {
            let rects = grid.rects(dirty, wide: 8, tall: 1)
            let data = TilePacker.pack(latest.buffer, rects, codec: .exact)
            if data.reduce(0, { $0 + $1.count }) <= link.bytes(in: 5, Self.liveBytes) {
                for i in dirty.indices where dirty[i] { dirty[i] = false; lossy[i] = false }
                totals.exact += 1
                sendTiles(rects, data, codec: .exact, refine: false, since: dirtySince)
                return refineSoon()
            }
            bigTiles = 12
        }
        if bigTiles > 0 { bigTiles -= 1 }

        guard let encoder else {  // a browser without video: JPEG, then exact
            let rects = grid.rects(dirty, wide: 8, tall: 2)
            let data = TilePacker.pack(latest.buffer, rects, codec: .jpeg)
            for i in dirty.indices where dirty[i] { dirty[i] = false; lossy[i] = true }
            needKey = false
            sendTiles(rects, data, codec: .jpeg, refine: false, since: dirtySince)
            return refineSoon()
        }
        let key = needKey, marked = dirty, since = dirtySince, mine = epoch
        dirty = Array(repeating: false, count: grid.count)
        needKey = false
        encoding = true
        encoder.encode(latest.buffer, key: key) { [weak self] out in
            guard let self, mine == self.epoch else { return }
            self.encoding = false
            if let out {
                for i in marked.indices where marked[i] { self.lossy[i] = true }
                if let codec = out.codec { self.peer?.post(json: ["t": "codec", "codec": codec]) }
                let id = self.takeID()
                let d = Wire.video(id: id, key: out.key, rects: self.grid.rects(marked), data: out.data)
                self.totals.video += 1
                self.videoFrames += 1
                self.transmit(d, id: id, since: since, refine: false)
            } else {  // skipped by the encoder; it stays to be sent
                if key { self.needKey = true }
                for i in marked.indices where marked[i] { self.dirty[i] = true }
                self.dirtySince = since
                return self.queue.asyncAfter(deadline: .now() + .milliseconds(4)) { [weak self] in
                    if mine == self?.epoch { self?.pump() }
                }
            }
            self.pump()
        }
    }

    /// Once something has been still for a moment, replace its video pixels
    /// with exact ones, in pieces small enough not to hold up new changes.
    private func refineSoon() {
        guard refineTimer == nil, lossy.contains(true) else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(12))
        t.setEventHandler { [weak self] in self?.refine() }
        t.resume()
        refineTimer = t
    }

    private func refine() {
        guard let latest, lossy.contains(true) else {
            refineTimer?.cancel()
            refineTimer = nil
            return
        }
        let now = Clock.now
        nudge(latest, now)
        guard !encoding, !flight.contains(where: \.refine), flight.count <= 1 else { return }
        var some = lossy.indices.map { lossy[$0] && !dirty[$0] && now - changed[$0] > Self.still }
        guard some.contains(true) else { return }
        let moving = changed.contains { now - $0 < Self.still }
        let most = link.bytes(in: 15, Self.refineBytes), budget = moving ? most / 4 : most
        var rects: [TileRect] = [], data: [Data] = [], size = 0
        let all = grid.rects(some, wide: 8, tall: 1)
        some = []
        for from in stride(from: 0, to: all.count, by: 12) where size < budget {
            let part = Array(all[from..<min(from + 12, all.count)])
            let packed = TilePacker.pack(latest.buffer, part, codec: .exact)
            rects += part
            data += packed
            size += packed.reduce(0) { $0 + $1.count }
        }
        for r in rects { for i in grid.indexes(r) { lossy[i] = false } }
        totals.refine += 1
        sendTiles(rects, data, codec: .exact, refine: true, since: now)
    }

    /// Some hardware decoders show a picture only once the next one arrives.
    /// When things go still, repeat the last picture to push it out.
    private func nudge(_ latest: Frame, _ now: Double) {
        guard let encoder, !encoding, nudges < 4, !dirty.contains(true),
              let last = flight.last, !last.refine, now - last.at > rtt + 50 else { return }
        nudges += 1
        encoding = true
        let mine = epoch
        encoder.encode(latest.buffer, key: false) { [weak self] out in
            guard let self, mine == self.epoch else { return }
            self.encoding = false
            if let out {
                self.peer?.post(Wire.video(id: self.takeID(), key: out.key, rects: [], data: out.data))
            }
            self.pump()
        }
    }

    private func takeID() -> UInt32 { defer { nextID &+= 1 }; return nextID }

    private func sendTiles(_ rects: [TileRect], _ data: [Data], codec: TilePacker.Codec, refine: Bool, since: Double) {
        let id = takeID()
        transmit(Wire.tiles(id: id, refine: refine, codec: codec, rects: rects, data: data), id: id, since: since, refine: refine)
    }

    private func transmit(_ d: Data, id: UInt32, since: Double, refine: Bool) {
        flight.append(Sent(id: id, at: Clock.now, drawn: since, bytes: d.count, refine: refine, alone: flight.isEmpty))
        bytes += d.count
        totals.bytes += d.count
        peer?.post(d)
    }

    // MARK: what the browser says back

    private func acked(_ m: [String: Any], _ now: Double) {
        guard let id = (m["id"] as? NSNumber)?.uint32Value, let i = flight.firstIndex(where: { $0.id == id }) else { return }
        let s = flight.remove(at: i)
        var working = 0.0   // the part the other computer needed, not the network
        if let at = Engine.number(m["at"], 0...1e15) {
            let got = Engine.number(m["got"], 0...at) ?? at
            working = at - got
            link.shown(bytes: s.bytes, sent: s.at, got: got, shown: at, alone: s.alone, video: (m["v"] as? Bool) ?? false)
            if let offset = link.offset { lastShown = at + offset }
            if !s.refine, let offset = link.offset {
                let delay = at + offset - s.drawn
                if delay > -5, delay < 60_000 {
                    delays.append(max(0, delay))
                    if history.count < 200_000 { history.append(max(0, delay)) }
                }
            }
        }
        if !s.refine { frames += 1 }
        adapt(took: now - s.at - working, now: now)
        pump()
    }

    private func adapt(took: Double, now: Double) {
        guard let encoder, let shape else { return }
        congested = took > rtt + 60 ? congested + 1 : 0
        let top = min(80_000_000, Int(Double(shape.pixelsWide * shape.pixelsHigh * shape.hz) * 0.35))
        if !rated, let first = link.firstRate(top: top) {
            rated = true
            bitrate = first
        } else if congested >= 3, now - rateChanged > 300 {
            bitrate = max(2_000_000, bitrate * 7 / 10)
        } else if congested == 0, now - rateChanged > 700, bitrate < top {
            bitrate = min(top, bitrate * 11 / 10)
        } else { return }
        rateChanged = now
        congested = 0
        encoder.setBitrate(bitrate)
    }

    private func everySecond() {
        guard let peer else { return }
        if Clock.now - heard > 6000 { return peer.postLost() }
        let mid = delays.isEmpty ? nil : delays.sorted()[delays.count / 2]
        status.fps = frames
        status.megabits = (Double(bytes) * 8 / 100_000).rounded() / 10
        if let mid { status.delay = (mid * 10).rounded() / 10 }
        peer.post(json: ["t": "stats", "fps": frames, "video": videoFrames, "delay": mid ?? NSNull(), "rtt": rtt, "work": link.work,
                           "mbps": status.megabits, "limit": bitrate / 1_000_000])
        note()
        delays = []
        link.nextSecond()
        bytes = 0; frames = 0; videoFrames = 0
        if startedAt > 0, latest == nil, encoder != nil || hello?.video == false, Clock.now - startedAt > 4000 {
            failed("The extra screen sent no picture, trying again")
        }
        if let old = flight.first, Clock.now - old.at > 3000 {
            let stuck = flight.count >= room
            flight = []
            if stuck {           // the page lost track; start clean
                needKey = true
                markAll()
            }
            pump()
        }
    }

    /// What the link is really like, for `log show --predicate 'subsystem == "dev.zaydk.SecondMonitor"'`.
    private func note() {
        guard !delays.isEmpty || !link.trips.isEmpty else { return }
        func p(_ v: [Double], _ q: Double) -> Int { v.isEmpty ? -1 : Int(v.sorted()[min(v.count - 1, Int(q * Double(v.count)))]) }
        let line = "screen \(serial): delay \(p(delays, 0.5))/\(p(delays, 0.95)) trip \(p(link.trips, 0.5))/\(p(link.trips, 0.95)) ms (median/slow), "
            + "\(frames) updates, \(videoFrames) video, \(status.megabits) Mbit/s, limit \(bitrate / 1_000_000), "
            + "decode \(Int(link.work)) ms, link \(Int((link.capacity ?? 0) / 1000)) Mbit/s"
        Self.log.notice("\(line, privacy: .public)")
    }

    /// For the benchmark, on `queue`: forget the delays so far, return the worst.
    public func resetHistory() -> Double { defer { history = [] }; return history.max() ?? 0 }

    /// For tests: whether everything on the other side is exact by now.
    public var settled: Bool {
        queue.sync { latest != nil && !encoding && flight.isEmpty && !dirty.contains(true) && !lossy.contains(true) }
    }
}
