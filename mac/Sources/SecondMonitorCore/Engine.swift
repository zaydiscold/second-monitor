import AppKit

/// What the menu shows.
public struct Status: Equatable, Sendable {
    public struct Request: Equatable, Sendable { public let code, name, address: String }
    public struct Viewer: Equatable, Sendable, Identifiable {
        public var key: String
        public var name: String
        public var side: Side
        public var connected = false
        public var size: String?
        public var fps = 0
        public var delay: Double?
        public var megabits = 0.0
        public var problem: String?
        public var needsPermission = false
        public var id: String { key }
    }
    public var listening = false
    public var problem: String?
    public var viewers: [Viewer] = []   // connected ones, nearest first
    public var request: Request?
    public var needsPermission: Bool { viewers.contains(where: \.needsPermission) }
    public init() {}
}

/// Everything about one Mac being a host: lets browsers in and gives each a
/// screen of its own. All state is on `queue`.
public final class Engine {
    public let queue = DispatchQueue(label: "second-monitor.engine", qos: .userInteractive)
    private let screenQueue = DispatchQueue(label: "second-monitor.screen", qos: .userInitiated)
    private let wall = Wall()
    private let store: Store
    private var settings: HostSettings
    private let source: () -> FrameSource
    private let virtual: Bool
    private let autoApprove: Bool
    private var server: WebServer?
    private var plainServer: WebServer?

    public var onStatus: ((Status) -> Void)?
    private var status = Status() { didSet { if status != oldValue { onStatus?(status) } } }

    /// A screen, whoever shows it right now.
    private final class Seat {
        let viewer: Viewer, serial: UInt32
        var peer: Peer?
        var left = 0     // grows when somebody comes or goes
        var status: Status.Viewer?
        init(_ v: Viewer, _ serial: UInt32) { viewer = v; self.serial = serial }
    }
    private var seats: [String: Seat] = [:]
    private var waiting: (peer: Peer, hello: Hello, number: Int, code: String)?
    private var lastPrompt = -1e9

    public init(store: Store, source: @escaping () -> FrameSource = { ScreenSource() }, virtualScreen: Bool = true, autoApprove: Bool = false) {
        self.store = store
        self.source = source
        self.autoApprove = autoApprove
        virtual = virtualScreen
        settings = store.load()
    }

    // MARK: on and off

    public func start(port: UInt16? = nil) {
        queue.async { [self] in
            if let port { settings.port = port }
            listen()
            DispatchQueue.global(qos: .utility).async { VideoEncoder.wake() }
        }
    }

    private func listen(trying left: [UInt16] = HostSettings.ports) {
        server?.stop()
        plainServer?.stop()
        plainServer = nil
        let page = Self.page()
        do {
            let s = WebServer(queue: queue, page: { page }) { [weak self] in self?.arrived($0) }
            s.onState = { [weak self] problem in
                self?.status.listening = problem == nil
                self?.status.problem = problem
            }
            s.onTaken = { [weak self] in self?.moveOn(left) }
            try s.start(port: settings.port, identity: try Certificate.load(folder: store.folder))
            server = s
            if settings.plain {
                let p = WebServer(queue: queue, page: { page }) { [weak self] in self?.arrived($0) }
                p.onTaken = { [weak self] in self?.moveOn(left) }
                try p.start(port: settings.port + 1, identity: nil)
                plainServer = p
            }
        } catch {
            status.listening = false
            status.problem = error.localizedDescription
        }
    }

    private func moveOn(_ left: [UInt16]) {
        var left = left
        left.removeAll { $0 == settings.port }
        guard let next = left.first else {
            status.listening = false
            status.problem = "Every port this app uses is taken by other programs"
            return
        }
        settings.port = next
        store.save(settings)
        listen(trying: Array(left.dropFirst()))
    }

    static func page() -> Data {
        // inside the app the file sits in Resources; a plain build has a bundle
        let url = Bundle.main.url(forResource: "page", withExtension: "html")
            ?? Bundle.module.url(forResource: "page", withExtension: "html")!
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? "Page missing"
        build = String(Store.hash(text).prefix(12))
        return Data(text.replacingOccurrences(of: "%BUILD%", with: build).utf8)
    }
    private static var build = ""   // set once before listening, on `queue`

    public func stop() {
        queue.sync {
            for s in seats.values {
                // Not "off": the page keeps looking, and is back when we are.
                let p = s.peer
                s.peer = nil
                s.viewer.detach()
                p?.close()
            }
            server?.stop()
            plainServer?.stop()
        }
        screenQueue.sync { wall.removeAll() }
    }

    public func update(_ change: @escaping (inout HostSettings) -> Void) {
        queue.async { [self] in
            let old = settings
            change(&settings)
            guard settings != old else { return }
            store.save(settings)
            if settings.port != old.port || settings.plain != old.plain { listen() }
            for (key, s) in settings.screens where s.side != old.screens[key]?.side { seats[key]?.viewer.move(to: s.side) }
        }
    }

    public var current: HostSettings { queue.sync { settings } }

    /// One screen, or all of them.
    public func disconnect(_ key: String? = nil) {
        queue.async {
            for (k, s) in self.seats where key == nil || k == key { s.peer?.send(json: ["t": "off"]); s.peer?.close() }
        }
    }

    public func place(_ key: String, _ side: Side) { update { $0.screens[key]?.side = side } }

    public func forgetAll() {
        disconnect()
        update { $0.paired = [:]; $0.screens = [:]; $0.scales = [:] }
    }

    /// Try again after the user allowed screen recording.
    public func retry() { queue.async { self.seats.values.forEach { $0.viewer.retry() } } }

    /// For benchmarks and tests.
    public var viewers: [Viewer] { queue.sync { seats.values.sorted { $0.serial < $1.serial }.map(\.viewer) } }

    // MARK: letting a browser in

    private func arrived(_ peer: Peer) {
        peer.onText = { [weak self, weak peer] d in
            guard let self, let peer, let m = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let kind = m["t"] as? String else { return }
            if kind == "hello" { return self.asked(m, peer) }
            self.seats.values.first { $0.peer === peer }?.viewer
                .received(kind, m, hello: kind == "view" ? Self.parse(m) : nil, now: Clock.now)
        }
        peer.onClose = { [weak self, weak peer] clean in
            guard let self, let peer else { return }
            if self.waiting?.peer === peer { self.waiting = nil; self.status.request = nil }
            for (key, s) in self.seats where s.peer === peer { self.left(key, s, clean: clean) }
        }
    }

    static func number(_ v: Any?, _ range: ClosedRange<Double>) -> Double? {
        guard let n = (v as? NSNumber)?.doubleValue, n.isFinite, range.contains(n) else { return nil }
        return n
    }

    private static func parse(_ m: [String: Any]) -> Hello? {
        guard let w = number(m["w"], 320...16384), let h = number(m["h"], 240...16384),
              let dpr = number(m["dpr"], 0.25...8), let hz = number(m["hz"], 1...1000) else { return nil }
        let raw = (m["name"] as? String) ?? "A browser"
        let name = String(raw.filter { $0.isLetter || $0.isNumber || " ()._-".contains($0) }.prefix(40))
        let sw = number(m["sw"], 1...16384) ?? w, sh = number(m["sh"], 1...16384) ?? h
        return Hello(w: Int(w), h: Int(h), display: "\(Int(sw))x\(Int(sh))", dpr: dpr, hz: Int(hz), video: m["video"] as? Bool ?? false, name: name)
    }

    private func asked(_ m: [String: Any], _ peer: Peer) {
        guard !seats.values.contains(where: { $0.peer === peer }), waiting?.peer !== peer,
              let h = Self.parse(m) else { return peer.close() }
        // A tab left open across an update of the app still runs the old page.
        if let b = m["build"] as? String, b != Self.build { return peer.send(json: ["t": "reload"]) }
        // One computer can show several screens: /?screen=2 in a second window.
        let number = Int(Self.number(m["screen"], 1...9) ?? 1)
        if autoApprove { return attach(peer, h, "test", number) }
        if let token = m["token"] as? String, settings.paired[Store.hash(token)] != nil {
            return attach(peer, h, Store.hash(token), number)
        }
        guard waiting == nil, Clock.now - lastPrompt > 3000 else { return peer.send(json: ["t": "wait"]) }
        lastPrompt = Clock.now
        let code = String(format: "%04d", Int.random(in: 0...9999))
        waiting = (peer, h, number, code)
        peer.send(json: ["t": "pair", "code": code])
        status.request = .init(code: code, name: h.name, address: peer.address)
        queue.asyncAfter(deadline: .now() + 120) { [weak self, weak peer] in
            guard let self, let peer, self.waiting?.peer === peer else { return }
            self.answer(false)
        }
    }

    public func answer(_ allow: Bool) {
        queue.async { [self] in
            guard let w = waiting else { return }
            waiting = nil
            status.request = nil
            guard allow else { w.peer.send(json: ["t": "refused"]); return w.peer.close() }
            let token = randomHex(32)
            settings.paired[Store.hash(token)] = w.hello.name
            store.save(settings)
            w.peer.send(json: ["t": "token", "token": token])
            attach(w.peer, w.hello, Store.hash(token), w.number)
        }
    }

    private func attach(_ peer: Peer, _ h: Hello, _ computer: String, _ number: Int) {
        let key = number == 1 ? computer : "\(computer)#\(number)"
        let seat = seats[key] ?? sit(key)
        let old = seat.peer
        seat.peer = peer
        seat.left += 1
        old?.send(json: ["t": "replaced"])
        old?.close()
        seat.viewer.attach(peer, h)
    }

    private func sit(_ key: String) -> Seat {
        let place = settings.screen(key, busy: seats.values.map(\.serial)), prefix = "\(place.serial) "
        store.save(settings)
        let mine = settings.scales.filter { $0.key.hasPrefix(prefix) }.map { (String($0.key.dropFirst(prefix.count)), $0.value) }
        let v = Viewer(key: key, serial: place.serial, side: place.side, scales: Dictionary(uniqueKeysWithValues: mine),
                       source: source(), wall: wall, screenQueue: screenQueue, virtual: virtual)
        v.onScale = { [weak self] display, s in self?.update { $0.scales[prefix + display] = s } }
        let seat = Seat(v, place.serial)
        v.onStatus = { [weak self, weak seat] s in self?.queue.async {
            seat?.status = s
            self?.show()
        } }
        seats[key] = seat
        return seat
    }

    private func show() {
        status.viewers = seats.values.sorted { $0.serial < $1.serial }.compactMap { $0.status?.connected == true ? $0.status : nil }
    }

    private func left(_ key: String, _ seat: Seat, clean: Bool) {
        seat.peer = nil
        seat.left += 1
        seat.viewer.detach()
        // Keep the screen through a Wi-Fi hiccup or a page reload.
        let mine = seat.left
        queue.asyncAfter(deadline: .now() + (clean ? 4 : 30)) { [self] in
            guard mine == seat.left, seats[key] === seat else { return }
            seats[key] = nil
            seat.viewer.end()
        }
    }
}
