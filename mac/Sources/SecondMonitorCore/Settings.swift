import CryptoKit
import Foundation

public struct HostSettings: Codable, Equatable, Sendable {
    /// Tried in turn when the chosen port is taken; the one that works is
    /// kept. Tailscale and many development tools like 8443.
    static let ports: [UInt16] = [7443, 7543, 7643, 9443]
    public var port: UInt16 = 7443
    public var side: Side = .left   // for a computer seen for the first time
    /// Every screen there has been, by the secret of its computer. The number
    /// is what macOS knows it by, so windows and settings find their way back.
    public struct Screen: Codable, Equatable, Sendable { public var side: Side; public var serial: UInt32 }
    public var screens: [String: Screen] = [:]
    /// Desktop scale by screen and the other computer's display, such as "1 1280x800": 1.25,
    /// whatever part of it the browser fills. Without an entry we use the
    /// scale that computer uses itself.
    public var scales: [String: Double] = [:]
    /// Also serve http on port + 1, for browsers that may not skip the
    /// certificate warning. Not encrypted, so off by default.
    public var plain = false
    /// SHA-256 of the secrets of computers allowed to connect, with names.
    public var paired: [String: String] = [:]

    public init() {}

    /// `busy`: numbers still on a desktop, though perhaps forgotten here.
    mutating func screen(_ key: String, busy: [UInt32] = []) -> Screen {
        if let s = screens[key] { return s }
        let used = Set(screens.values.map(\.serial) + busy)
        let s = Screen(side: side, serial: (1...).first { !used.contains($0) }!)
        screens[key] = s
        return s
    }

    public init(from decoder: Decoder) throws {  // tolerate missing keys
        let c = try decoder.container(keyedBy: CodingKeys.self)
        port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? 7443
        side = try c.decodeIfPresent(Side.self, forKey: .side) ?? .left
        scales = try c.decodeIfPresent([String: Double].self, forKey: .scales) ?? [:]
        plain = try c.decodeIfPresent(Bool.self, forKey: .plain) ?? false
        screens = try c.decodeIfPresent([String: Screen].self, forKey: .screens) ?? [:]
        paired = try c.decodeIfPresent([String: String].self, forKey: .paired) ?? [:]
    }
}

public final class Store {
    public let folder: URL
    private var file: URL { folder.appendingPathComponent("settings.json") }

    public init(folder: URL? = nil) throws {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Second Monitor")
        try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    public func load() -> HostSettings {
        guard let d = try? Data(contentsOf: file) else { return HostSettings() }
        return (try? JSONDecoder().decode(HostSettings.self, from: d)) ?? HostSettings()
    }

    public func save(_ s: HostSettings) {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(s) else { return }
        try? d.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
