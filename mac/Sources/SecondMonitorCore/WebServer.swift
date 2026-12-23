import CryptoKit
import Foundation
import Network
import Security

/// One browser tab, connected by WebSocket.
public final class Peer {
    let connection: NWConnection
    public let address: String
    let secure: Bool
    fileprivate let queue: DispatchQueue
    var onText: ((Data) -> Void)?
    var onClose: ((_ clean: Bool) -> Void)?
    private(set) var closed = false
    private var buffer = Data()
    private var message = Data()

    init(_ connection: NWConnection, address: String, secure: Bool, queue: DispatchQueue) {
        self.connection = connection
        self.address = address
        self.secure = secure
        self.queue = queue
    }

    func send(_ data: Data, opcode: UInt8 = 2) { push(WebSocket.frame(data, opcode: opcode)) }

    private func push(_ framed: Data) {
        guard !closed else { return }
        connection.send(content: framed,
                        completion: .contentProcessed { [weak self] error in
            if error != nil { self?.finish(clean: false) }
        })
    }

    /// From any queue; the order is kept.
    func post(_ data: Data, opcode: UInt8 = 2) {
        let framed = WebSocket.frame(data, opcode: opcode)
        queue.async { self.push(framed) }
    }

    func post(json: [String: Any]) {
        if let d = try? JSONSerialization.data(withJSONObject: json) { post(d, opcode: 1) }
    }

    func postLost() { queue.async { self.finish(clean: false) } }

    func send(json: [String: Any]) {
        if let d = try? JSONSerialization.data(withJSONObject: json) { send(d, opcode: 1) }
    }

    func close() {
        guard !closed else { return }
        connection.send(content: WebSocket.frame(Data([0x03, 0xE8]), opcode: 8),
                        completion: .contentProcessed { [connection] _ in connection.cancel() })
        finish(clean: true)
    }

    fileprivate func finish(clean: Bool) {
        guard !closed else { return }
        closed = true
        if !clean { connection.cancel() }
        onClose?(clean)
    }

    fileprivate func read(_ first: Data) {
        buffer = first
        parse()
        receive()
    }

    private func receive() {
        guard !closed else { return }
        // holds on to self: the pending read is what keeps a peer alive
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, end, error in
            guard !self.closed else { return }
            if let data { self.buffer.append(data); self.parse() }
            if end || error != nil { return self.finish(clean: false) }
            self.receive()
        }
    }

    private func parse() {
        while !closed {
            switch WebSocket.next(&buffer) {
            case .more: return
            case .bad: return finish(clean: false)
            case let .frame(opcode, final, body):
                switch opcode {
                case 0, 1, 2:
                    message.append(body)
                    guard message.count <= 65536 else { return finish(clean: false) }
                    if final { let m = message; message = Data(); onText?(m) }
                case 8:
                    connection.send(content: WebSocket.frame(body.prefix(2), opcode: 8),
                                    completion: .contentProcessed { [connection] _ in connection.cancel() })
                    return finish(clean: true)
                case 9: send(body, opcode: 10)
                default: break
                }
            }
        }
    }
}

enum WebSocket {
    enum Parsed: Equatable { case more, bad, frame(UInt8, Bool, Data) }

    static func accept(_ key: String) -> String {
        let magic = key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        return Data(Insecure.SHA1.hash(data: Data(magic.utf8))).base64EncodedString()
    }

    static func frame(_ body: Data, opcode: UInt8) -> Data {
        var out = Data(capacity: body.count + 10)
        out.append(0x80 | opcode)
        switch body.count {
        case ..<126: out.append(UInt8(body.count))
        case ..<65536:
            out.append(126)
            withUnsafeBytes(of: UInt16(body.count).bigEndian) { out.append(contentsOf: $0) }
        default:
            out.append(127)
            withUnsafeBytes(of: UInt64(body.count).bigEndian) { out.append(contentsOf: $0) }
        }
        out.append(body)
        return out
    }

    /// Take one frame off the front. Browsers must mask, and we only ever
    /// expect short messages.
    static func next(_ data: inout Data) -> Parsed {
        let b = [UInt8](data.prefix(14))
        guard b.count >= 2 else { return .more }
        guard b[0] & 0x70 == 0, b[1] & 0x80 != 0 else { return .bad }
        var n = Int(b[1] & 0x7F), at = 2
        if n == 126 {
            guard b.count >= 4 else { return .more }
            n = Int(b[2]) << 8 | Int(b[3]); at = 4
        } else if n == 127 { return .bad }
        guard data.count >= at + 4 + n else { return .more }
        let mask = Array(b[at..<at + 4])
        let from = data.startIndex + at + 4
        var body = [UInt8](data[from..<from + n])
        for i in body.indices { body[i] ^= mask[i & 3] }
        data = Data(data[(from + n)...])
        return .frame(b[0] & 15, b[0] & 0x80 != 0, Data(body))
    }
}

/// Serves the page and its WebSocket, only to nearby computers.
final class WebServer {
    private var listener: NWListener?
    private let queue: DispatchQueue
    private let page: () -> Data
    private let onPeer: (Peer) -> Void
    var onState: ((String?) -> Void)?   // nil when listening, else the problem
    var onTaken: (() -> Void)?          // the port belongs to another program
    private(set) var port: UInt16 = 0
    private var open = 0

    init(queue: DispatchQueue, page: @escaping () -> Data, onPeer: @escaping (Peer) -> Void) {
        self.queue = queue
        self.page = page
        self.onPeer = onPeer
    }

    func start(port: UInt16, identity: SecIdentity?) throws {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 4
        var tls: NWProtocolTLS.Options?
        if let identity {
            let t = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(t.securityProtocolOptions, sec_identity_create(identity)!)
            sec_protocol_options_set_min_tls_protocol_version(t.securityProtocolOptions, .TLSv12)
            sec_protocol_options_add_tls_application_protocol(t.securityProtocolOptions, "http/1.1")
            tls = t
        }
        // Encryption is added per connection by Doorman, so that somebody who
        // leaves out https:// is sent to the right address, not to a dead page.
        let params = NWParameters(tls: nil, tcp: tcp)
        if let tls {
            Doorman.tls = tls
            params.defaultProtocolStack.applicationProtocols.insert(
                NWProtocolFramer.Options(definition: Doorman.definition), at: 0)
        }
        params.allowLocalEndpointReuse = true
        params.serviceClass = .interactiveVideo
        // IPv4 only: macOS refuses the label of the fast lane on a socket that
        // takes both kinds. The address people type is an IPv4 one.
        (params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port) ?? .any)
        l.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: self.port = l.port?.rawValue ?? port; self.onState?(nil)
            case .failed(let e), .waiting(let e):
                l.cancel()
                if e == .posix(.EADDRINUSE) { self.onTaken?() } else { self.onState?(e.localizedDescription) }
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c, secure: identity != nil) }
        l.start(queue: queue)
        listener = l
    }

    func stop() { listener?.cancel(); listener = nil }

    private func accept(_ c: NWConnection, secure: Bool) {
        guard case let .hostPort(host, _) = c.endpoint, Nearby.isNearby(host), open < 32 else {
            return c.cancel()
        }
        open += 1
        var counted = true
        let address = "\(host)".components(separatedBy: "%")[0]
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: Self.fastLane(c.endpoint)
            case .failed: c.cancel()
            case .cancelled: if counted { counted = false; self?.open -= 1 }
            default: break
            }
        }
        c.start(queue: queue)
        // a connection that never asks for anything does not get to linger
        var asked = false
        queue.asyncAfter(deadline: .now() + 20) { if !asked { c.cancel() } }
        head(c, Data()) { [weak self] request, rest in
            asked = true
            guard let self else { return c.cancel() }
            guard let request else { return self.reply(c, "400 Bad Request", "text/plain", Data()) }
            if secure, c.metadata(definition: NWProtocolTLS.definition) == nil {
                return self.redirect(c, request)
            }
            self.route(c, request, rest, address: address, secure: secure)
        }
    }

    /// A router sends what is labelled as live video (AF41) ahead of downloads.
    /// The service class alone puts no label in the packets, and
    /// Network.framework has no setting for it, so find the socket by who is at
    /// its other end.
    private static func fastLane(_ who: NWEndpoint) {
        guard case let .hostPort(.ipv4(host), port) = who else { return }
        for fd in 3..<min(getdtablesize(), 4096) {
            var a = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size), label: Int32 = 34 << 2
            let found = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &n) } } == 0
            guard found, a.sin_family == sa_family_t(AF_INET), UInt16(bigEndian: a.sin_port) == port.rawValue,
                  withUnsafeBytes(of: a.sin_addr.s_addr, { Data($0) }) == host.rawValue else { continue }
            setsockopt(fd, IPPROTO_IP, IP_TOS, &label, socklen_t(MemoryLayout<Int32>.size))
            return
        }
    }

    private func head(_ c: NWConnection, _ got: Data, done: @escaping (HTTPRequest?, Data) -> Void) {
        if let end = got.range(of: Data("\r\n\r\n".utf8)) {
            return done(HTTPRequest(got[..<end.lowerBound]), Data(got[end.upperBound...]))
        }
        guard got.count < 16384 else { return done(nil, Data()) }
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, end, error in
            guard let data, error == nil, let self else { return c.cancel() }
            if end && data.isEmpty { return c.cancel() }
            self.head(c, got + data, done: done)
        }
    }

    private func route(_ c: NWConnection, _ r: HTTPRequest, _ rest: Data, address: String, secure: Bool) {
        guard r.method == "GET" else { return reply(c, "405 Method Not Allowed", "text/plain", Data()) }
        switch r.path {
        case "/": reply(c, "200 OK", "text/html; charset=utf-8", page())
        case "/ws":
            // Another web page may open a socket here, but not hide its origin.
            guard r.headers["upgrade"]?.lowercased() == "websocket",
                  let key = r.headers["sec-websocket-key"], let host = r.headers["host"],
                  r.headers["origin"] == "http\(secure ? "s" : "")://\(host)"
            else { return reply(c, "403 Forbidden", "text/plain", Data()) }
            let answer = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                + "Connection: Upgrade\r\nSec-WebSocket-Accept: \(WebSocket.accept(key))\r\n\r\n"
            c.send(content: Data(answer.utf8), completion: .contentProcessed { _ in })
            let peer = Peer(c, address: address, secure: secure, queue: queue)
            onPeer(peer)
            peer.read(rest)
        default: reply(c, "404 Not Found", "text/plain", Data())
        }
    }

    private func redirect(_ c: NWConnection, _ r: HTTPRequest) {
        // only ever to ourselves: the name must look like one, with our port
        guard let host = r.headers["host"],
              host.range(of: #"^[A-Za-z0-9.\-]+:[0-9]{1,5}$"#, options: .regularExpression) != nil
        else { return reply(c, "400 Bad Request", "text/plain", Data()) }
        reply(c, "307 Temporary Redirect", "text/plain", Data("Use https://\(host)/".utf8), extra: "Location: https://\(host)/\r\n")
    }

    private func reply(_ c: NWConnection, _ status: String, _ kind: String, _ body: Data, extra: String = "") {
        let head = "HTTP/1.1 \(status)\r\n\(extra)Content-Type: \(kind)\r\nContent-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Frame-Options: DENY\r\n"
            + "X-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'none'; "
            + "script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src blob: data:; connect-src 'self'\r\n"
            + "Connection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
               completion: .contentProcessed { _ in
            self.queue.asyncAfter(deadline: .now() + 1) { c.cancel() }
        })
    }
}

/// Looks at the first byte of a connection: TLS starts with 0x16, and gets
/// encryption added; anything else passes through to be redirected.
final class Doorman: NWProtocolFramerImplementation {
    static let label = "Doorman"
    static let definition = NWProtocolFramer.Definition(implementation: Doorman.self)
    static var tls: NWProtocolTLS.Options?
    private var decided = false

    init(framer: NWProtocolFramer.Instance) {}
    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult { .willMarkReady }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        if !decided {
            var first: UInt8?
            _ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: 1) { bytes, _ in
                first = bytes?.first
                return 0  // only look
            }
            guard let first else { return 1 }
            decided = true
            do {
                if first == 0x16, let tls = Self.tls { try framer.prependApplicationProtocol(options: tls) }
            } catch {
                framer.markFailed(error: nil)
                return 0
            }
            framer.passThroughOutput()
            framer.markReady()
        }
        // Handing everything on ourselves includes the bytes looked at above,
        // which passThroughInput would leave behind.
        while true {
            var n = 0
            _ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: 65536) { bytes, _ in
                n = bytes?.count ?? 0
                return 0
            }
            guard n > 0, framer.deliverInputNoCopy(length: n, message: .init(instance: framer), isComplete: false) else { return 1 }
        }
    }

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {}
    func wakeup(framer: NWProtocolFramer.Instance) {}
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}
}

struct HTTPRequest {
    let method, path: String
    let headers: [String: String]

    init?(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return nil }
        method = String(first[0])
        path = String(first[1].split(separator: "?", omittingEmptySubsequences: false)[0])
        var h: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            h[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        headers = h
    }
}

public enum Nearby {
    public struct Address: Equatable, Sendable {
        public let ip, interface: String
        public var isCable: Bool { ip.hasPrefix("169.254.") || interface.hasPrefix("bridge") }
    }

    /// Private, link-local, shared (Tailscale) and loopback addresses only.
    static func isNearby(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let a): return isNearby(v4: [UInt8](a.rawValue))
        case .ipv6(let a):
            if let four = a.asIPv4 { return isNearby(v4: [UInt8](four.rawValue)) }
            return a.isLoopback || a.isLinkLocal || a.isUniqueLocal
        default: return false
        }
    }

    static func isNearby(v4 b: [UInt8]) -> Bool {
        b[0] == 10 || b[0] == 127 || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254)
            || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 100 && (64...127).contains(b[1]))
    }

    /// This Mac's addresses that another computer could open, best first.
    public static func addresses() -> [Address] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found: [Address] = []
        for p in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0 }) {
            let name = String(cString: p.pointee.ifa_name)
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  p.pointee.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(sa, socklen_t(sa.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST)
            found.append(Address(ip: String(cString: text), interface: name))
        }
        // a cable beats Wi-Fi, which is usually en0 on a laptop
        return found.sorted { ($0.isCable ? 0 : 1, $0.interface) < ($1.isCable ? 0 : 1, $1.interface) }
    }
}

extension IPv6Address {
    var isUniqueLocal: Bool { rawValue.first.map { $0 & 0xFE == 0xFC } ?? false }
}

/// The self-signed certificate that keeps the picture private on Wi-Fi.
enum Certificate {
    static func load(folder: URL) throws -> SecIdentity {
        let p12 = folder.appendingPathComponent("identity.p12")
        let secret = folder.appendingPathComponent("identity.key")
        if let found = try? read(p12, secret) { return found }
        try make(p12, secret, folder)
        return try read(p12, secret)
    }

    private static func read(_ p12: URL, _ secret: URL) throws -> SecIdentity {
        let password = try String(contentsOf: secret, encoding: .utf8)
        var options: [CFString: Any] = [kSecImportExportPassphrase: password]
        if #available(macOS 15, *) { options[kSecImportToMemoryOnly] = true }
        var items: CFArray?
        let status = SecPKCS12Import(try Data(contentsOf: p12) as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[CFString: Any]])?.first,
              let identity = first[kSecImportItemIdentity] else {
            throw ScreenError("The certificate could not be read (\(status))")
        }
        return identity as! SecIdentity
    }

    private static func make(_ p12: URL, _ secret: URL, _ folder: URL) throws {
        let old = umask(0o077)
        defer { umask(old) }
        let password = randomHex(24)
        try password.write(to: secret, atomically: true, encoding: .utf8)
        let key = folder.appendingPathComponent("tmp.key"), crt = folder.appendingPathComponent("tmp.crt")
        defer { try? FileManager.default.removeItem(at: key); try? FileManager.default.removeItem(at: crt) }
        try openssl("req", "-x509", "-newkey", "rsa:2048", "-sha256", "-nodes", "-days", "3650",
                    "-subj", "/CN=Second Monitor", "-addext", "subjectAltName=DNS:localhost",
                    "-addext", "extendedKeyUsage=serverAuth", "-keyout", key.path, "-out", crt.path)
        try openssl("pkcs12", "-export", "-inkey", key.path, "-in", crt.path,
                    "-passout", "file:\(secret.path)", "-out", p12.path)
        for f in [p12, secret] {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
        }
    }

    private static func openssl(_ args: String...) throws {
        let p = Process(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        p.arguments = args
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let text = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw ScreenError("openssl failed: \(String(decoding: text.suffix(300), as: UTF8.self))")
        }
    }
}

func randomHex(_ bytes: Int) -> String {
    var b = [UInt8](repeating: 0, count: bytes)
    precondition(SecRandomCopyBytes(kSecRandomDefault, bytes, &b) == errSecSuccess)
    return b.map { String(format: "%02x", $0) }.joined()
}
