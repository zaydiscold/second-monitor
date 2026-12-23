import Foundation

/// What one connection and the computer behind it can do, learned from its
/// answers. Everything is in milliseconds; capacity in bits per millisecond.
struct Link {
    private var best: [(rtt: Double, offset: Double)] = []   // the quickest beat of each second
    private var rates: [Double] = []
    private var works: [Double] = []
    private(set) var trips: [Double] = []
    private var lately: [Double] = []                        // the last two seconds of trips
    private var there: [Double] = []                         // and of the way there alone
    /// When the last beat they answered was sent. Whatever left before it has arrived.
    private(set) var answered = 0.0

    var ready: Bool { !best.isEmpty }
    /// The round trip without queues in the way.
    var rtt: Double { best.map(\.rtt).min() ?? 20 }
    /// Add to a time of theirs to get ours. The quickest beat tells it best.
    var offset: Double? { best.min { $0.rtt < $1.rtt }?.offset }
    /// How long they need for one picture, waiting in line not counted. The
    /// best of the last few: only a computer that is slow every time is slow,
    /// and one that was busy for a moment is fast again at once.
    var work: Double { works.min() ?? 5 }
    private var last = 0.0
    /// Slow starts and waits for a turn on the air only ever make a connection
    /// look slower than it is, so the better samples count.
    var capacity: Double? { rates.count >= 3 ? rates.sorted()[rates.count * 3 / 4] : nil }
    /// A round trip as slow as one in ten is.
    var lag: Double { lately.isEmpty ? rtt : lately.sorted()[lately.count * 9 / 10] }

    mutating func beat(sent: Double, theirs: Double, now: Double) {
        let trip = now - sent
        guard trip >= 0 else { return }
        trips.append(trip)
        lately.append(trip)
        if lately.count > 40 { lately.removeFirst() }
        answered = max(answered, sent)
        let new = (rtt: trip, offset: sent + trip / 2 - theirs)
        if let last = best.last { if trip < last.rtt { best[best.count - 1] = new } } else { best = [new] }
        if let offset { there.append(theirs + offset - sent) }
        if there.count > 40 { there.removeFirst() }
    }

    mutating func nextSecond() {
        trips = []
        guard let last = best.last else { return }
        best.append(last)
        if best.count > 30 { best.removeFirst() }
    }

    /// A picture arrived at `got` and was shown at `shown`, both by their
    /// clock. `alone`: nothing else was on its way, so its journey says how
    /// fast the connection is.
    mutating func shown(bytes: Int, sent: Double, got: Double, shown: Double, alone: Bool, video: Bool) {
        if video {
            works.append(max(0, shown - max(got, last)))
            if works.count > 4 { works.removeFirst() }
            last = shown
        }
        // small ones say more about the wait for a turn on the air than about speed
        guard alone, bytes > 60_000, let offset else { return }
        rates.append(Double(bytes) * 8 / max(0.3, got + offset - sent - rtt / 2))
        if rates.count > 15 { rates.removeFirst() }
    }

    /// Whether pictures get there without a wait, however long the answers
    /// take. Answers travel without our label for the fast lane, and stand in
    /// line behind whatever this Mac is downloading.
    var clear: Bool { there.count >= 5 && way < rtt / 2 + 60 }
    /// A way there as slow as one in ten is.
    private var way: Double { there.sorted()[there.count * 9 / 10] }

    /// Whether something sent then must have arrived, answered or not: it had
    /// three times as long as nine in ten take. Exact pieces that did may not
    /// hold up a new picture.
    func arrived(sent: Double, now: Double) -> Bool { there.count >= 5 && now - sent > max(150, 3 * way) }

    /// How many pictures may be on their way at once: enough that none waits
    /// here for an answer on uneven Wi-Fi, few enough that none queue up in
    /// front of a slow computer. `load` limits them by size. Where only the
    /// answers are slow nothing queues up, so up to two seconds of them.
    func room(gap: Double) -> Int {
        if slow(gap) { return min(8, 1 + Int(((rtt + Self.ours) / work).rounded(.up))) }
        let most = clear ? max(8, 2000 / gap) : 8
        return Int(min(most, 3 + ((lag + Self.ours) / gap).rounded(.down)))
    }

    private static let ours = 8.0  // reading and encoding
    private func slow(_ gap: Double) -> Bool { work > gap * 1.8 }

    /// How long to hold the next picture for a slow computer that has one to
    /// work on since `began` (our clock), so that it arrives as that one is
    /// done, showing what is on the screen then and not a while ago. Always a
    /// little early: some decoders finish a picture only when the next one
    /// comes, and would otherwise look slow because we wait, forever.
    func hold(gap: Double, began: Double, now: Double) -> Double {
        slow(gap) ? min(100, max(0, began + work * 0.85 - rtt / 2 - Self.ours - now)) : 0
    }

    /// A first video rate that keeps each picture on the wire for a quarter
    /// of the time between two.
    func firstRate(top: Int) -> Int? { capacity.map { min(top, max(8_000_000, Int($0 * 1000 / 4))) } }

    /// Bytes that may be on their way at once: what fits in a round trip, and
    /// `ms` worth of waiting in line. Scrolling and typing send nothing large
    /// enough to learn the speed from; with slow answers a fixed few KB would
    /// then hold everything up, so 20 Mbit/s is assumed.
    func load(queue ms: Double) -> Int {
        guard clear else { return bytes(in: rtt + ms, 100_000...4_000_000) }
        return min(4_000_000, max(100_000, Int((capacity ?? 20_000) * (min(2000, lag) + ms) / 8)))
    }

    /// The finest detail video pictures get, as the encoder counts: lower is
    /// finer. A slow connection shows a slightly rougher picture sooner; exact
    /// pixels follow once it is still. Nil where size does not matter.
    var detail: Int? { (capacity ?? 0) < 250_000 ? 27 : nil }

    /// Bytes that take `ms` to send, within limits.
    func bytes(in ms: Double, _ limits: ClosedRange<Int>) -> Int {
        guard let capacity else { return limits.lowerBound }
        return min(max(Int(capacity * ms / 8), limits.lowerBound), limits.upperBound)
    }
}
