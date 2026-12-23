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
    static let refineBytes = 60_000...900_000  // about how much of that to send at once
    static let liveBytes = 30_000...360_000    // small changes up to this skip video altogether
    /// How long the video hardware may take, in ms, before what changed goes
    /// out in rough pieces instead. It is shared with every other program and
    /// now and then sits on a picture for seconds.
    static let patience = 80
    static let firstDetail = 34                // of a first picture on a slow or unknown connection: about half the size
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
    private var turn = 0             // grows with every picture given to an encoder
    private var late = false         // the video hardware sits on that picture; pieces go out meanwhile
    private var lateSince = 0.0
    private var needKey = true
    private var fresh = true         // nothing real has been sent yet
    private var bigTiles = 0         // frames for which exact pixels are not worth trying
    private var refineTimer: DispatchSourceTimer?
    private var startedAt = 0.0
    private var nudges = 0

    // the connection
    private struct Sent { let id: UInt32; let at: Double; let drawn, newest: Double; let bytes: Int; let refine, alone: Bool }
    private var flight: [Sent] = []
    private var nextID: UInt32 = 1
    private var heard = 0.0
    private var link = Link()
    private var bitrate = 20_000_000
    private var rated = false
    private var lastShown = 0.0      // when they finished a picture, by our clock
    private var holding = false
    private var congested = 0
    private var troubledSince = 0.0  // when the first of those was sent
    private var rougher = 0          // steps of detail given up for a connection in trouble
    private var detail = 0
    private var rateChanged = 0.0
    private var beater: DispatchSourceTimer?
    private var ticker: DispatchSourceTimer?

    // statistics
    /// For the benchmark: one message's way. `newest` is the latest picture in
    /// it; `got` and `shown` are by the browser's clock.
    public struct Trip { public let newest, sent, got, shown: Double; public let bytes: Int; public let refine, video: Bool }
    public var onTrip: ((Trip) -> Void)?
    private var delays: [Double] = []
    private var bytes = 0, frames = 0, videoFrames = 0
    public private(set) var history: [Double] = []   // delays, for the benchmark
    public private(set) var totals = (bytes: 0, video: 0, exact: 0, refine: 0, skipped: 0, bridged: 0)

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
            rougher = 0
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
        fresh = true
        flight = []
        startedAt = Clock.now
        if hello?.video == true {  // without an encoder it is JPEG, as for old browsers
            encoder = makeEncoder(s)
        }
        peer?.post(json: ["t": "screen", "w": s.pixelsWide, "h": s.pixelsHigh, "tile": Grid.size,
                            "scale": s.scale, "pw": s.pointsWide, "ph": s.pointsHigh, "hz": s.hz])
        status.size = "\(s.pointsWide) × \(s.pointsHigh)"
        status.problem = nil
        let mine = epoch
        wakeDecoder(s)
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

    /// Decoders take a while over their first picture. An empty one, a few KB
    /// that the page does not show, has them ready when the real one arrives.
    private func wakeDecoder(_ s: ScreenShape) {
        var empty: CVPixelBuffer?
        CVPixelBufferCreate(nil, s.pixelsWide, s.pixelsHigh, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &empty)
        guard let empty else { return }
        encode(empty, key: true, quantiser: 40) { [weak self] out in
            guard let self else { return }
            if let out {
                self.needKey = false
                if let codec = out.codec { self.peer?.post(json: ["t": "codec", "codec": codec]) }
                self.peer?.post(Wire.video(id: self.takeID(), key: true, rects: [], data: out.data))
            }
            self.pump()
        }
    }

    private func makeEncoder(_ s: ScreenShape) -> VideoEncoder? {
        let e = try? VideoEncoder(width: s.pixelsWide, height: s.pixelsHigh, fps: s.hz, bitrate: bitrate, queue: queue)
        detail = 0
        if let e { setDetail(of: e) }
        return e
    }

    /// One picture at a time. When the hardware does not answer, `undo` runs
    /// and rough pieces go out until it does. The late picture then still goes
    /// to the page, as later ones build on it, but is not shown.
    private func encode(_ buffer: CVPixelBuffer, key: Bool, quantiser: Int? = nil,
                        undo: @escaping () -> Void = {}, done: @escaping (VideoEncoder.Output?) -> Void) {
        guard let encoder, !encoding else { return }
        turn += 1
        encoding = true
        let mine = epoch, now = turn
        encoder.encode(buffer, key: key, quantiser: quantiser) { [weak self] out in
            guard let self, mine == self.epoch, now == self.turn else { return }
            self.encoding = false
            guard self.late else { return done(out) }
            self.late = false
            Self.log.notice("screen \(self.serial): the video hardware took \(Int(Clock.now - self.lateSince) + Self.patience) ms over a picture")
            if key { self.needKey = out == nil }
            if let out {
                if let codec = out.codec { self.peer?.post(json: ["t": "codec", "codec": codec]) }
                self.peer?.post(Wire.video(id: self.takeID(), key: out.key, rects: [], data: out.data))
            }
            self.pump()
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(Self.patience)) { [weak self] in
            guard let self, mine == self.epoch, now == self.turn, self.encoding else { return }
            self.late = true
            self.lateSince = Clock.now
            undo()
            self.pump()
        }
    }

    private func setDetail(of e: VideoEncoder?) {
        let new = link.detail.map { min(39, $0 + 3 * rougher) } ?? (rougher > 0 ? 24 + 3 * rougher : 1)
        guard new != detail else { return }
        detail = new
        e?.setDetail(new)
    }

    private func endPicture() {
        epoch += 1
        source.stop()
        cursor.stop()
        encoder?.stop()
        encoder = nil
        encoding = false
        late = false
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

    /// Whether another picture would only wait behind those on their way.
    private var full: Bool {
        let now = Clock.now, there = flight.filter { $0.refine && link.arrived(sent: $0.at, now: now) }
        return flight.count - there.count >= link.room(gap: 1000 / Double(shape?.hz ?? 60))
            || onTheirWay - there.reduce(0) { $0 + $1.bytes } > link.load(queue: 25)
    }
    private var onTheirWay: Int { flight.reduce(0) { $0 + $1.bytes } }

    private func pump() {
        guard let latest, peer != nil, !encoding || late else { return }
        let count = dirty.lazy.filter { $0 }.count
        guard count > 0 else { return refineSoon() }
        guard !full else { return }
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
        if !needKey || late, !fresh, bigTiles == 0, count <= max(24, grid.count / 10) {
            let rects = grid.rects(dirty, wide: 8, tall: 1)
            let data = TilePacker.pack(latest.buffer, rects, codec: .exact)
            if data.reduce(0, { $0 + $1.count }) <= link.bytes(in: 8, Self.liveBytes) {
                for i in dirty.indices where dirty[i] { dirty[i] = false; lossy[i] = false }
                totals.exact += 1
                sendTiles(rects, data, codec: .exact, refine: false, since: dirtySince)
                return refineSoon()
            }
            bigTiles = 12
        }
        if bigTiles > 0 { bigTiles -= 1 }

        if late {  // no video for the moment: rough pieces, then exact
            let rects = grid.rects(dirty, wide: 8, tall: 2)
            let data = TilePacker.rough(latest.buffer, rects)
            for i in dirty.indices where dirty[i] { dirty[i] = false; lossy[i] = true }
            fresh = false
            totals.bridged += 1
            sendTiles(rects, data, codec: .jpeg, refine: false, since: dirtySince)
            return refineSoon()
        }
        guard encoder != nil else {  // a browser without video: JPEG, then exact
            let rects = grid.rects(dirty, wide: 8, tall: 2)
            let data = TilePacker.pack(latest.buffer, rects, codec: .jpeg)
            for i in dirty.indices where dirty[i] { dirty[i] = false; lossy[i] = true }
            needKey = false
            fresh = false
            sendTiles(rects, data, codec: .jpeg, refine: false, since: dirtySince)
            return refineSoon()
        }
        let key = needKey, marked = dirty, since = dirtySince, newest = latest.time, mine = epoch
        let undo = { [weak self] in
            guard let self else { return }
            for i in marked.indices where marked[i] { self.dirty[i] = true }
            self.dirtySince = since
        }
        dirty = Array(repeating: false, count: grid.count)
        let first = key || fresh
        needKey = false
        encode(latest.buffer, key: key, quantiser: first && link.detail != nil ? Self.firstDetail : nil, undo: undo) { [weak self] out in
            guard let self else { return }
            if let out {
                self.fresh = false
                for i in marked.indices where marked[i] { self.lossy[i] = true }
                if let codec = out.codec { self.peer?.post(json: ["t": "codec", "codec": codec]) }
                let id = self.takeID()
                let d = Wire.video(id: id, key: out.key, rects: self.grid.rects(marked), data: out.data)
                self.totals.video += 1
                self.videoFrames += 1
                self.transmit(d, id: id, since: since, newest: newest, refine: false)
            } else {  // skipped by the encoder; it stays to be sent
                if key { self.needKey = true }
                undo()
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
        // on a long way several pieces may follow each other, as long as they do not queue
        let under = flight.lazy.filter(\.refine).count
        guard !encoding || late, under < 4 && flight.count - under <= 1 || link.clear && under < 100 else { return }
        let piece = link.bytes(in: 8, Self.refineBytes)
        guard under == 0 || onTheirWay + piece <= link.load(queue: 10) else { return }
        var some = lossy.indices.map { lossy[$0] && !dirty[$0] && now - changed[$0] > Self.still }
        guard some.contains(true) else { return }
        let moving = changed.contains { now - $0 < Self.still }
        guard !moving || under == 0 else { return }
        let budget = moving ? piece / 4 : piece, step = budget < 200_000 ? 4 : 12
        var rects: [TileRect] = [], data: [Data] = [], size = 0
        let all = grid.rects(some, wide: 8, tall: 1)
        some = []
        for from in stride(from: 0, to: all.count, by: step) where size < budget {
            let part = Array(all[from..<min(from + step, all.count)])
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
        guard encoder != nil, !encoding, nudges < 4, !dirty.contains(true),
              let last = flight.last, !last.refine, now - last.at > rtt + 50 else { return }
        nudges += 1
        encode(latest.buffer, key: false) { [weak self] out in
            guard let self else { return }
            if let out {
                self.peer?.post(Wire.video(id: self.takeID(), key: out.key, rects: [], data: out.data))
            }
            self.pump()
        }
    }

    private func takeID() -> UInt32 { defer { nextID &+= 1 }; return nextID }

    private func sendTiles(_ rects: [TileRect], _ data: [Data], codec: TilePacker.Codec, refine: Bool, since: Double) {
        let id = takeID()
        transmit(Wire.tiles(id: id, refine: refine, codec: codec, rects: rects, data: data), id: id, since: since, newest: latest?.time ?? since, refine: refine)
    }

    private func transmit(_ d: Data, id: UInt32, since: Double, newest: Double, refine: Bool) {
        flight.append(Sent(id: id, at: Clock.now, drawn: since, newest: newest, bytes: d.count, refine: refine, alone: flight.isEmpty))
        bytes += d.count
        totals.bytes += d.count
        peer?.post(d)
    }

    // MARK: what the browser says back

    private func acked(_ m: [String: Any], _ now: Double) {
        guard let id = (m["id"] as? NSNumber)?.uint32Value, let i = flight.firstIndex(where: { $0.id == id }) else { return }
        let s = flight.remove(at: i)
        var took = now - s.at   // on the network, there and back
        if let at = Engine.number(m["at"], 0...1e15) {
            let got = Engine.number(m["got"], 0...at) ?? at
            took -= at - got
            onTrip?(Trip(newest: s.newest, sent: s.at, got: got, shown: at, bytes: s.bytes, refine: s.refine, video: (m["v"] as? Bool) ?? false))
            link.shown(bytes: s.bytes, sent: s.at, got: got, shown: at, alone: s.alone, video: (m["v"] as? Bool) ?? false)
            if let offset = link.offset {
                lastShown = at + offset
                took = min(took, got + offset - s.at + rtt / 2)   // a late answer is no late picture
            }
            if !s.refine, let offset = link.offset {
                let delay = at + offset - s.drawn
                if delay > -5, delay < 60_000 {
                    delays.append(max(0, delay))
                    if history.count < 200_000 { history.append(max(0, delay)) }
                }
            }
        }
        if !s.refine { frames += 1 }
        if !late { adapt(took: took, now: now) }   // rough pieces are large, that is no trouble
        pump()
    }

    private func adapt(took: Double, now: Double) {
        guard let encoder, let shape else { return }
        // many late ones in a moment are a hiccup, which nobody can send around
        if took <= rtt + 60 { congested = 0 } else {
            if congested == 0 { troubledSince = now - took }
            congested += 1
        }
        defer { setDetail(of: encoder) }
        let top = min(80_000_000, Int(Double(shape.pixelsWide * shape.pixelsHigh * shape.hz) * 0.35))
        if !rated, let first = link.firstRate(top: top) {
            rated = true
            bitrate = first
        } else if congested >= 3, now - troubledSince > 350, now - rateChanged > 300 {
            bitrate = max(VideoEncoder.leastBitrate(width: shape.pixelsWide, height: shape.pixelsHigh, fps: shape.hz), bitrate * 7 / 10)
            rougher = min(4, rougher + 1)
        } else if congested == 0, now - rateChanged > 700, bitrate < top || rougher > 0 {
            bitrate = min(top, bitrate * 11 / 10)
            rougher = max(0, rougher - 1)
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
        if late, Clock.now - lateSince > 5000, let shape, let new = makeEncoder(shape) {  // that one is lost
            turn += 1
            encoding = false
            late = false
            if let encoder { DispatchQueue.global(qos: .utility).async { encoder.stop() } }  // which may wait for it
            encoder = new
            needKey = true   // what is on their screen already is right
            pump()
        }
        bytes = 0; frames = 0; videoFrames = 0
        if startedAt > 0, latest == nil, encoder != nil || hello?.video == false, Clock.now - startedAt > 4000 {
            failed("The extra screen sent no picture, trying again")
        }
        // Unanswered though later beats were: the page lost it. If those are
        // missing too it is the connection, and everything is still to come.
        if let old = flight.first, Clock.now - old.at > 3000, link.answered > old.at + 1000 {
            let stuck = full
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
