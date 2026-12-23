import CoreVideo
import Network
import XCTest
@testable import SecondMonitorCore

final class CoreTests: XCTestCase {
    func testGridMarksEverySquareTouched() {
        let g = Grid(width: 1920, height: 1200)
        XCTAssertEqual(g.count, 30 * 19)
        XCTAssertEqual(g.tiles(in: CGRect(x: 70, y: 70, width: 10, height: 10)), [31])
        // a pixel of slack on each side
        XCTAssertEqual(g.tiles(in: CGRect(x: 64, y: 64, width: 64, height: 64)).count, 9)
        XCTAssertEqual(g.tiles(in: CGRect(x: 1900, y: 1190, width: 500, height: 500)), [29 + 18 * 30])
        XCTAssertEqual(g.tiles(in: CGRect(x: 5000, y: 5000, width: 5, height: 5)), [])
    }

    func testRectsCoverExactlyTheMarkedSquares() {
        var rng = SystemRandomNumberGenerator()
        for (w, h) in [(1920, 1200), (1366, 768), (2560, 1600), (650, 490)] {
            let g = Grid(width: w, height: h)
            for limit in [(8, 1), (8, 2), (Int.max, Int.max)] {
                let marked = (0..<g.count).map { _ in Int.random(in: 0..<3, using: &rng) == 0 }
                var seen = [Int](repeating: 0, count: g.count)
                for r in g.rects(marked, wide: limit.0, tall: limit.1) {
                    XCTAssertLessThanOrEqual(r.x + r.w, w)
                    XCTAssertLessThanOrEqual(r.y + r.h, h)
                    if limit.1 != .max { XCTAssertLessThanOrEqual(r.h, limit.1 * Grid.size) }
                    for i in g.indexes(r) { seen[i] += 1 }
                }
                XCTAssertEqual(seen, marked.map { $0 ? 1 : 0 })
            }
        }
    }

    func testExactPiecesSurviveUnchanged() throws {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 300, 200, kCVPixelFormatType_32BGRA, nil, &made)
        let b = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(b, [])
        let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), stride = CVPixelBufferGetBytesPerRow(b)
        for y in 0..<200 { for x in 0..<1200 { base[y * stride + x] = UInt8.random(in: 0...255) } }
        let r = TileRect(x: 64, y: 128, w: 236, h: 72)
        let z = try XCTUnwrap(TilePacker.pack(b, [r], codec: .exact).first)
        let back = [UInt8](try (z as NSData).decompressed(using: .zlib) as Data)
        XCTAssertEqual(back.count, 236 * 72 * 4)
        for y in 0..<r.h { for x in 0..<r.w {
            let p = (r.y + y) * stride + (r.x + x) * 4, q = (y * r.w + x) * 4
            XCTAssertTrue(back[q] == base[p + 2] && back[q + 1] == base[p + 1] && back[q + 2] == base[p] && back[q + 3] == 255)
        } }
        CVPixelBufferUnlockBaseAddress(b, [])
    }

    func testShapes() {
        let plain = ScreenShape(pixelsWide: 1920, pixelsHigh: 1200, scale: 1, hz: 59)
        XCTAssertFalse(plain.retina); XCTAssertEqual(plain.pointsWide, 1920); XCTAssertEqual(plain.hz, 60)
        let scaled = ScreenShape(pixelsWide: 1921, pixelsHigh: 1201, scale: 1.25, hz: 144)
        XCTAssertEqual([scaled.pixelsWide, scaled.pixelsHigh, scaled.pointsWide, scaled.pointsHigh, scaled.hz], [1920, 1200, 1536, 960, 144])
        // any browser window: whole points, sharp, and no more than a sliver unused
        for scale in [1, 1.1, 1.25, 1.5, 1.65, 1.75, 2, 2.5, 3] {
            for w in 1200...1300 { for h in [650, 651, 937, 1003, 1200] {
                let s = ScreenShape(pixelsWide: w, pixelsHigh: h, scale: scale, hz: 60)
                XCTAssertTrue(s.pixelsWide % 2 + s.pixelsHigh % 2 + s.pointsWide % 2 + s.pointsHigh % 2 == 0)
                XCTAssertTrue((0...8).contains(w - s.pixelsWide) && (0...8).contains(h - s.pixelsHigh), "\(w)x\(h) \(s)")
                XCTAssertEqual(Double(s.pixelsWide), Double(s.pointsWide) * s.scale, accuracy: 2)
                if s.scale == 2 { XCTAssertEqual(s.pixelsWide, s.pointsWide * 2) }
            } }
        }
        let small = ScreenShape(pixelsWide: 700, pixelsHigh: 400, scale: 2, hz: 60)
        XCTAssertGreaterThanOrEqual(small.pointsWide, 640); XCTAssertGreaterThanOrEqual(small.pointsHigh, 360)
        XCTAssertLessThanOrEqual(ScreenShape(pixelsWide: 99999, pixelsHigh: 99999, scale: 1, hz: 60).pixelsWide, 5120)
    }

    func testPlacement() {
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982), other = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        let big = CGSize(width: 1920, height: 1200)
        func one(_ s: Side, _ others: [CGRect] = []) -> CGPoint { Wall.places(main: main, others: others, mine: [(s, big)])[0] }
        XCTAssertEqual(one(.left), CGPoint(x: -1920, y: -109))
        XCTAssertEqual(one(.left, [other]).x, -2920)
        XCTAssertEqual(one(.right).x, 1512)
        XCTAssertEqual(one(.above), CGPoint(x: -204, y: -1200))
        // however many, none overlap and each touches another
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let mine = (0..<Int.random(in: 1...6, using: &rng)).map { _ in (side: Side.allCases.randomElement(using: &rng)!,
                size: CGSize(width: Int.random(in: 320...1300, using: &rng) * 2, height: Int.random(in: 180...800, using: &rng) * 2)) }
            let all = [main, other] + zip(mine, Wall.places(main: main, others: [other], mine: mine)).map { CGRect(origin: $1, size: $0.size) }
            for (i, r) in all.enumerated() {
                let rest = all.enumerated().filter { $0.offset != i }.map(\.element)
                XCTAssertFalse(rest.contains { let x = $0.intersection(r); return x.width > 0 && x.height > 0 }, "\(all)")
                XCTAssertTrue(rest.contains { $0.intersects(r.insetBy(dx: -1, dy: -1)) }, "\(all)")
            }
        }
    }

    func testLinkSuitsTheOtherComputer() {
        func link(rtt: Double, work: Double, megabits: Double) -> Link {
            var l = Link()
            for i in 0..<20 {
                let t = Double(i) * 50
                l.beat(sent: t, theirs: t + rtt / 2 - 5000, now: t + rtt)
                let got = t + rtt / 2 + 100_000 * 8 / (megabits * 1000) - 5000
                l.shown(bytes: 100_000, sent: t, got: got, shown: got + work, alone: true, video: true)
            }
            return l
        }
        let cable = link(rtt: 1, work: 4, megabits: 900), wifi = link(rtt: 6, work: 5, megabits: 150), pi = link(rtt: 6, work: 40, megabits: 150)
        XCTAssertEqual(wifi.capacity! / 1000, 150, accuracy: 1)
        XCTAssertEqual(pi.work, 40, accuracy: 0.001)
        XCTAssertEqual([cable, wifi, pi].map { $0.room(gap: 1000 / 60) }, [3, 3, 2])
        // the Pi started on a picture 10 ms ago: the next leaves 13 ms from now
        XCTAssertEqual(pi.hold(gap: 1000 / 60, began: 1000, now: 1010), 13, accuracy: 0.01)
        XCTAssertEqual(pi.hold(gap: 1000 / 60, began: 1000, now: 1100), 0)
        XCTAssertEqual(wifi.hold(gap: 1000 / 60, began: 1000, now: 1000), 0)
        // busy for a moment: fast again with the first quick picture
        var busy = pi
        busy.shown(bytes: 1000, sent: 0, got: 50_000, shown: 50_005, alone: false, video: true)
        XCTAssertEqual(busy.room(gap: 1000 / 60), 3)
        XCTAssertEqual(busy.hold(gap: 1000 / 60, began: 1000, now: 1000), 0)
        // a decoder that shows a picture only when the next one comes: after a
        // slow spell our own waiting must not keep it slow
        var holds = link(rtt: 6, work: 300, megabits: 150), t = 100_000.0, rounds = 0
        while holds.hold(gap: 1000 / 60, began: 0, now: 0) > 0, rounds < 100 {
            let next = t + holds.hold(gap: 1000 / 60, began: t, now: t) + 3 + 10
            holds.shown(bytes: 1000, sent: 0, got: t, shown: next, alone: false, video: true)
            t = next; rounds += 1
        }
        XCTAssertLessThan(rounds, 40)
        XCTAssertGreaterThan(link(rtt: 80, work: 5, megabits: 50).room(gap: 1000 / 60), 6)
        XCTAssertEqual(cable.firstRate(top: 48_000_000), 48_000_000)
        XCTAssertEqual(Double(wifi.firstRate(top: 80_000_000)!), 37_500_000, accuracy: 400_000)
        XCTAssertEqual(link(rtt: 6, work: 5, megabits: 10).firstRate(top: 48_000_000), 8_000_000)
        XCTAssertGreaterThan(cable.bytes(in: 5, 90_000...360_000), wifi.bytes(in: 5, 90_000...360_000))
        XCTAssertEqual(Link().room(gap: 1000 / 60), 4)   // nothing known yet
        XCTAssertNil(Link().firstRate(top: 1))
    }

    func testLinkOnUnevenWiFi() {
        func link(megabits: [Double], trips: [Double]) -> Link {
            var l = Link()
            for (i, trip) in trips.enumerated() {
                let t = Double(i) * 50
                l.beat(sent: t, theirs: t + trip / 2, now: t + trip)
            }
            for (i, speed) in megabits.enumerated() {
                let t = Double(i) * 50 + l.rtt / 2 - l.offset!
                l.shown(bytes: 100_000, sent: Double(i) * 50, got: t + 800 / speed, shown: t + 800 / speed, alone: true, video: false)
            }
            return l
        }
        let quick = Array(repeating: 6.0, count: 40)
        // a few samples held up on the air do not make a connection slow
        XCTAssertEqual(link(megabits: [20, 50, 50, 50, 10, 50, 50, 50], trips: quick).capacity! / 1000, 50, accuracy: 0.1)
        // one slow trip in twenty changes nothing, one in five does
        let calm = quick.enumerated().map { $0.offset % 20 == 7 ? 60 : $0.element }
        let uneven = quick.enumerated().map { $0.offset % 5 == 4 ? 60 : $0.element }
        XCTAssertEqual(link(megabits: [], trips: calm).lag, 6)
        XCTAssertEqual(link(megabits: [], trips: uneven).lag, 60)
        XCTAssertEqual(link(megabits: [], trips: calm).room(gap: 1000 / 60), 3)
        XCTAssertEqual(link(megabits: [], trips: uneven).room(gap: 1000 / 60), 7)
        // and once the slow trips are two seconds old it is forgotten
        XCTAssertEqual(link(megabits: [], trips: uneven + quick).lag, 6)
        // 50 Mbit/s for 6 + 25 ms is 194 KB
        let wifi = link(megabits: [50, 50, 50], trips: quick), cable = link(megabits: [900, 900, 900], trips: quick)
        XCTAssertEqual(Double(wifi.load(queue: 25)), 193_750, accuracy: 100)
        XCTAssertEqual(Link().load(queue: 25), 100_000)
        // rougher pictures only where size matters, and until that is known
        XCTAssertEqual([Link(), wifi, cable].map(\.detail), [27, 27, nil])
        // the last beat sent that got its answer, in whatever order they come
        var l = Link()
        l.beat(sent: 100, theirs: 0, now: 180)
        l.beat(sent: 50, theirs: 0, now: 190)
        XCTAssertEqual(l.answered, 100)
    }

    func testSlowAnswersHoldNothingUp() {
        // there in 10 ms each time; answers take 10 ms at first, then up to 800
        func link(there: (Int) -> Double, back: (Int) -> Double, measured: Int = 5) -> Link {
            var l = Link()
            for i in 0..<60 {
                let t = Double(i) * 50, one = there(i)
                l.beat(sent: t, theirs: t + one - 5000, now: t + one + back(i))
            }
            for i in 0..<measured { let t = Double(i) * 50; l.shown(bytes: 100_000, sent: t, got: t + 26 - 5000, shown: t + 27 - 5000, alone: true, video: false) }
            return l
        }
        let slowBack = link(there: { _ in 10 }, back: { $0 < 5 ? 10 : Double($0 % 8) * 100 + 100 })
        let queued = link(there: { $0 < 5 ? 10 : Double($0 % 8) * 100 + 100 }, back: { _ in 10 })
        XCTAssertTrue(slowBack.clear)
        XCTAssertFalse(queued.clear)
        XCTAssertGreaterThan(slowBack.room(gap: 1000 / 60), 45)   // 800 ms of pictures
        XCTAssertEqual(queued.room(gap: 1000 / 60), 8)
        XCTAssertGreaterThan(slowBack.load(queue: 25), 4 * queued.load(queue: 25))
        // also while the speed is unknown: 20 Mbit/s for 800 ms is 2 MB
        XCTAssertGreaterThan(link(there: { _ in 10 }, back: { _ in 800 }, measured: 0).load(queue: 0), 2_000_000 - 1)
        XCTAssertFalse(Link().clear)
        XCTAssertTrue(slowBack.arrived(sent: 0, now: 200))
        XCTAssertFalse(slowBack.arrived(sent: 0, now: 100))
        XCTAssertFalse(queued.arrived(sent: 0, now: 2000))   // up to 800 ms there
        XCTAssertTrue(queued.arrived(sent: 0, now: 2500))
        XCTAssertFalse(Link().arrived(sent: 0, now: 1e6))
    }

    func testPacketsCarryTheLabelForLiveVideo() throws {
        let q = DispatchQueue(label: "t"), server = WebServer(queue: q, page: { Data() }, onPeer: { _ in }), up = expectation(description: "up")
        server.onState = { _ in up.fulfill() }
        try q.sync { try server.start(port: 0, identity: nil) }
        defer { q.sync { server.stop() } }
        wait(for: [up], timeout: 5)
        func name(_ fd: Int32, _ get: (Int32, UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<socklen_t>) -> Int32) -> UInt16? {
            var a = sockaddr_in(), n = socklen_t(16)
            let ok = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { get(fd, $0, &n) } } == 0
            return ok && a.sin_family == sa_family_t(AF_INET) ? UInt16(bigEndian: a.sin_port) : nil
        }
        let me = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(me) }
        var to = sockaddr_in()
        to.sin_len = 16; to.sin_family = sa_family_t(AF_INET); to.sin_addr.s_addr = inet_addr("127.0.0.1"); to.sin_port = q.sync { server.port }.bigEndian
        XCTAssertEqual(withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(me, $0, 16) } }, 0)
        let mine = try XCTUnwrap(name(me, getsockname))
        var label: Int32 = 0
        for _ in 0..<100 where label == 0 {
            usleep(20_000)
            for fd in Int32(3)..<256 where name(fd, getpeername) == mine {
                var n = socklen_t(4)
                getsockopt(fd, IPPROTO_IP, IP_TOS, &label, &n)
            }
        }
        XCTAssertEqual(label, 0x88)
    }

    func testEveryScreenKeepsItsNumber() {
        var s = HostSettings()
        XCTAssertEqual([s.screen("a"), s.screen("b"), s.screen("a")].map(\.serial), [1, 2, 1])
        s.screens["a"] = nil
        XCTAssertEqual(s.screen("c", busy: [1]).serial, 3)
        XCTAssertEqual(s.screen("d").serial, 1)
    }

    func testRefreshRates() {
        let hz = [59, 61, 74, 75, 90, 119, 143, 165, 240, 37, 50, 82].map { ScreenShape(pixelsWide: 1920, pixelsHigh: 1080, scale: 1, hz: $0).hz }
        XCTAssertEqual(hz, [60, 60, 75, 75, 90, 120, 144, 144, 144, 60, 60, 60])
    }

    /// Macs without the low-latency encoder use the next best.
    func testRoughPiecesAreSmallAndWhole() throws {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, 200, 100, kCVPixelFormatType_32BGRA, nil, &b)
        CVPixelBufferLockBaseAddress(b!, [])
        let p = CVPixelBufferGetBaseAddress(b!)!.assumingMemoryBound(to: UInt8.self), step = CVPixelBufferGetBytesPerRow(b!)
        for y in 0..<100 { for x in 0..<200 { for (c, v) in [40, 90, x < 128 ? 200 : 20, 255].enumerated() { p[y * step + x * 4 + c] = UInt8(v) } } }
        CVPixelBufferUnlockBaseAddress(b!, [])
        let rects = [TileRect(x: 0, y: 0, w: 128, h: 100), TileRect(x: 128, y: 64, w: 72, h: 36)]
        for (r, d) in zip(rects, TilePacker.rough(b!, rects)) {
            XCTAssertLessThan(d.count, r.w * r.h)
            let image = try XCTUnwrap(NSBitmapImageRep(data: d))
            XCTAssertEqual([image.pixelsWide, image.pixelsHigh], [r.w, r.h])
            XCTAssertEqual(image.colorAt(x: r.w / 2, y: r.h / 2)!.redComponent, r.x == 0 ? 200 / 255 : 20 / 255, accuracy: 0.03)
        }
        XCTAssertEqual(TilePacker.rough(b!, []).count, 0)
    }

    func testEveryKindOfEncoderWorks() throws {
        for kind in 0..<3 {
            let q = DispatchQueue(label: "t"), e = try VideoEncoder(width: 1280, height: 800, fps: 60, bitrate: 20_000_000, kinds: kind..<3, queue: q)
            e.setDetail(27)
            for i in 0..<5 {
                var b: CVPixelBuffer?
                CVPixelBufferCreate(nil, 1280, 800, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
                let done = expectation(description: "kind \(kind), picture \(i) comes straight out")
                e.encode(b!, key: i == 0, quantiser: i == 1 ? 34 : nil) { XCTAssertNotNil($0); XCTAssertEqual($0?.key, i == 0); done.fulfill() }
                wait(for: [done], timeout: 5)
            }
            e.stop()
        }
    }

    func testWebSocket() {
        XCTAssertEqual(WebSocket.accept("dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")  // RFC 6455
        var hello = Data([0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58, 0x81])
        XCTAssertEqual(WebSocket.next(&hello), .frame(1, true, Data("Hello".utf8)))
        XCTAssertEqual(hello.count, 1)
        XCTAssertEqual(WebSocket.next(&hello), .more)
        var bare = Data([0x81, 0x05, 1, 2, 3, 4, 5]); XCTAssertEqual(WebSocket.next(&bare), .bad)  // not masked
        var huge = Data([0x82, 0xFF] + [UInt8](repeating: 0xFF, count: 12)); XCTAssertEqual(WebSocket.next(&huge), .bad)
        XCTAssertEqual([UInt8](WebSocket.frame(Data(count: 70000), opcode: 2).prefix(10)), [0x82, 127, 0, 0, 0, 0, 0, 1, 0x11, 0x70])
    }

    func testOnlyNearbyAddresses() {
        for a in ["192.168.0.2", "10.1.2.3", "172.16.0.1", "169.254.9.9", "100.84.1.1", "127.0.0.1", "::1", "fe80::1", "fd00::1", "::ffff:192.168.0.2"] {
            XCTAssertTrue(Nearby.isNearby(NWEndpoint.Host(a)), a)
        }
        for a in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "2606:4700::1", "::ffff:8.8.8.8"] {
            XCTAssertFalse(Nearby.isNearby(NWEndpoint.Host(a)), a)
        }
    }

    func testRequests() {
        let r = HTTPRequest(Data("GET /ws?x=1 HTTP/1.1\r\nHost: a:1\r\nUpgrade: websocket".utf8))
        XCTAssertEqual(r?.path, "/ws"); XCTAssertEqual(r?.headers["host"], "a:1")
        for bad in ["", "GET /", "GET / HTTP/2\r\n", "GET / HTTP/1.1\r\nbroken"] { XCTAssertNil(HTTPRequest(Data(bad.utf8)), bad) }
    }

    /// What the other encoders of this Mac write, and the same with the
    /// promise: bitstream_restriction_flag 1, max_num_reorder_frames 0.
    func testAnnexB() {
        XCTAssertEqual(VideoEncoder.annexB([0, 0, 0, 2, 9, 8, 0, 0, 0, 1, 7]), Data([0, 0, 0, 1, 9, 8, 0, 0, 0, 1, 7]))
        XCTAssertNil(VideoEncoder.annexB([0, 0, 0, 9, 1]))
        XCTAssertNil(VideoEncoder.annexB([0, 0, 0, 0]))
    }

    func testSettingsFromOlderFilesAndPrivacy() throws {
        let s = try JSONDecoder().decode(HostSettings.self, from: Data(#"{"side":"right"}"#.utf8))
        XCTAssertEqual(s.side, .right); XCTAssertEqual(s.port, 7443); XCTAssertFalse(s.plain)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try Store(folder: folder)
        store.save(s)
        XCTAssertEqual(store.load(), s)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("settings.json").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testCertificateIsMadeOnceAndReused() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try Store(folder: folder)
        func der() throws -> Data {
            var c: SecCertificate?
            SecIdentityCopyCertificate(try Certificate.load(folder: folder), &c)
            return SecCertificateCopyData(try XCTUnwrap(c)) as Data
        }
        XCTAssertEqual(try der(), try der())
    }

    /// Makes a real extra screen, so only on request: SM_DISPLAY=1 swift test
    func testRealScreenTakesEverySizeAndNeverTouchesTheMainOne() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_DISPLAY"] == "1")
        let main = CGDisplayBounds(CGMainDisplayID()), pixels = CGDisplayCopyDisplayMode(CGMainDisplayID())!.pixelWidth
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        let right = ids.prefix(Int(n)).map { CGDisplayBounds($0).maxX }.max()!
        let done = expectation(description: "done"), wall = Wall(), screen = VirtualScreen(serial: 77), second = VirtualScreen(serial: 78)  // not the app's own
        DispatchQueue.global().async {
            // full screen at several scales, then browser windows of odd sizes
            for (w, h, scale) in [(1920, 1200, 1), (1920, 1200, 1.25), (1920, 1200, 1), (1923, 951, 1.5), (1366, 651, 1), (1920, 937, 1),
                                  (2560, 1269, 2), (1707, 819, 1.25), (1920, 1200, 1.5)] {
                let shape = ScreenShape(pixelsWide: w, pixelsHigh: h, scale: scale, hz: 60), t = Clock.now
                do { try wall.apply(screen, shape, side: .right) } catch { XCTFail("\(w)x\(h) \(scale): \(error)") }
                let b = screen.bounds
                print("SIZE", w, h, scale, b, Int(Clock.now - t), "ms")
                XCTAssertEqual(b.size, CGSize(width: shape.pointsWide, height: shape.pointsHigh))
                XCTAssertEqual(b.minX, right, "beside the other screens, not over them")
                XCTAssertEqual(CGDisplayBounds(CGMainDisplayID()), main)
                XCTAssertEqual(CGDisplayCopyDisplayMode(CGMainDisplayID())?.pixelWidth, pixels)
            }
            // a second one at a rate of its own, then the first changes size and leaves
            func beside() { let a = screen.bounds, b = second.bounds; print("TWO", a, b); XCTAssertEqual(a.minX, right); XCTAssertEqual(b.minX, a.maxX) }
            for hz in [75, 144] {
                let shape = ScreenShape(pixelsWide: 1280, pixelsHigh: 720, scale: 1, hz: hz), t = Clock.now
                do { try wall.apply(second, shape, side: .right) } catch { XCTFail("\(hz) Hz: \(error)") }
                print("RATE", hz, CGDisplayCopyDisplayMode(second.id)?.refreshRate ?? 0, Int(Clock.now - t), "ms")
                beside()
            }
            do { try wall.apply(screen, ScreenShape(pixelsWide: 1920, pixelsHigh: 1009, scale: 1.5, hz: 60), side: .right) } catch { XCTFail("\(error)") }
            usleep(300_000); beside()
            wall.remove(screen); usleep(500_000)
            XCTAssertEqual(second.bounds.minX, right, "moves up when the nearer one leaves")
            XCTAssertEqual(CGDisplayBounds(CGMainDisplayID()), main)
            wall.remove(second)
            done.fulfill()
        }
        wait(for: [done], timeout: 50)
    }

    func testMovesOnFromATakenPort() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        // like Tailscale does: only one address of this port is taken
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_len = 16; a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var n = socklen_t(16)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
            Darwin.bind(fd, p, 16) + listen(fd, 1) + getsockname(fd, p, &n)
        } }
        let taken = UInt16(bigEndian: a.sin_port)
        let store = try Store(folder: folder)
        let engine = Engine(store: store, virtualScreen: false)
        let up = expectation(description: "listening")
        up.assertForOverFulfill = false
        engine.onStatus = { if $0.listening { up.fulfill() } }
        engine.start(port: taken)
        wait(for: [up], timeout: 5)
        XCTAssertNotEqual(engine.current.port, taken)
        XCTAssertEqual(store.load().port, engine.current.port)
        engine.stop()
    }

    /// Windows decoders hold pictures back unless the stream says that none
    /// are ever out of order.
    func testStreamAllowsImmediateDecoding() throws {
        let q = DispatchQueue(label: "t")
        let e = try VideoEncoder(width: 1920, height: 1200, fps: 60, bitrate: 20_000_000, queue: q)
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1920, 1200, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        let done = expectation(description: "encoded")
        var out: VideoEncoder.Output?
        e.encode(b!, key: true) { out = $0; done.fulfill() }
        wait(for: [done], timeout: 5)
        let d = [UInt8](try XCTUnwrap(out).data)
        let next = try XCTUnwrap((4..<d.count).first { d[$0..<$0 + 4].elementsEqual([0, 0, 0, 1]) })
        // profile 100 with a VUI that ends in max_num_reorder_frames = 0;
        // any change of the header deserves a fresh look with ffmpeg
        XCTAssertEqual(Data(d[4..<next]).map { String(format: "%02x", $0) }.joined(), "27640032ac131434078025e9a80868083c20108d80")
        XCTAssertEqual(out?.codec, "avc1.640032")
    }
}
