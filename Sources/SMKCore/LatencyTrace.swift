// Compile-time-gated (Main.swift, `#if SMK_LATENCY_TRACE`) firmware
// self-timing: scan period statistics and press-to-send latency. Pure and
// allocation-free; formats by hand because Embedded Swift string
// interpolation allocates and kb_log takes a C string.
//
//   A = scan start -> router.send returned (scan, debounce, key events,
//       report build, transport call)
//   B = first raw contact seen -> router.send returned (A plus the debounce wait)
//
// A flush happens only while no key is down, so the print (UART/CDC, a few
// ms) lands in idle time and shows up as one late period instead of
// corrupting a measured press.

struct LatencyStat {
    var minV: UInt32 = .max
    var maxV: UInt32 = 0
    var sum: UInt64 = 0
    var n: UInt32 = 0

    mutating func record(_ v: UInt32) {
        if v < minV { minV = v }
        if v > maxV { maxV = v }
        sum &+= UInt64(v)
        n &+= 1
    }

    var avg: UInt32 { n == 0 ? 0 : UInt32(truncatingIfNeeded: sum / UInt64(n)) }
}

struct LatencyTrace {
    private(set) var period = LatencyStat()
    private(set) var late: UInt32 = 0
    private(set) var pressA = LatencyStat()
    private(set) var pressB = LatencyStat()
    private var lastStart: UInt32 = 0
    private var hasLast = false
    private var edgeUs: UInt32 = 0
    private var edgePending = false
    private var lastFlush: UInt32 = 0
    private var flushArmed = false

    init() {}

    mutating func scanStarted(nowUs: UInt32) {
        if hasLast {
            let p = nowUs &- lastStart
            period.record(p)
            if p > smkScanPeriodUs &+ smkScanPeriodUs / 2 { late &+= 1 }
        }
        lastStart = nowUs
        hasLast = true
    }

    /// Forget the previous scan start (after the loop sat idle on purpose),
    /// so the resume gap is not counted as a period.
    mutating func resync() { hasLast = false }

    /// Per scan, before the send: arms the press edge only while a transition
    /// toward pressed is pending (raw down, debounced still up). A pending
    /// release never arms.
    mutating func observeScan(raw: KeyBitset, clean: KeyBitset, nowUs: UInt32) {
        if raw.hasPositionNotIn(clean) { rawEdgeSeen(nowUs: nowUs) }
    }

    /// Per scan, after the send attempt: disarms the edge when raw has
    /// returned to the debounced state and no report is waiting to go out
    /// (a rejected glitch). A press that completed was already recorded by
    /// `reportSent`; one whose send was refused stays armed (`sendPending`).
    mutating func scanFinished(raw: KeyBitset, clean: KeyBitset, sendPending: Bool) {
        if raw == clean && !sendPending { edgePending = false }
    }

    /// First scan start where raw != debounced; idempotent until `reportSent`.
    mutating func rawEdgeSeen(nowUs: UInt32) {
        if !edgePending {
            edgeUs = nowUs
            edgePending = true
        }
    }

    mutating func reportSent(nowUs: UInt32, scanStartUs: UInt32) {
        guard edgePending else { return }
        pressA.record(nowUs &- scanStartUs)
        pressB.record(nowUs &- edgeUs)
        edgePending = false
    }

    /// True when idle (no key down), at least 1 s since the last flush, and a
    /// press was recorded since.
    mutating func shouldFlush(nowUs: UInt32, anyKeyDown: Bool) -> Bool {
        if !flushArmed {
            lastFlush = nowUs
            flushArmed = true
            return false
        }
        guard !anyKeyDown, pressA.n > 0, nowUs &- lastFlush >= 1_000_000 else { return false }
        lastFlush = nowUs
        return true
    }

    /// ASCII, NUL-terminated; returns the length (without the NUL). Clears
    /// the statistics it just reported.
    mutating func format(into line: inout InlineArray<128, UInt8>) -> Int {
        var n = 0
        func put(_ s: StaticString) {
            s.withUTF8Buffer { for b in $0 where n < 120 { line[n] = b; n += 1 } }
        }
        func num(_ v: UInt32) {
            var digits = InlineArray<10, UInt8>(repeating: 0)
            var d = 0
            var x = v
            repeat { digits[d] = UInt8(48 + x % 10); x /= 10; d += 1 } while x > 0
            while d > 0 && n < 120 { d -= 1; line[n] = digits[d]; n += 1 }
        }
        func triple(_ s: LatencyStat) {
            num(s.n == 0 ? 0 : s.minV); put("/"); num(s.avg); put("/"); num(s.maxV)
        }
        put("[SMK] trace period us min/avg/max=")
        triple(period)
        put(" late="); num(late)
        put(" | press A="); triple(pressA)
        put(" B="); triple(pressB)
        put(" n="); num(pressA.n)
        line[n] = 0
        period = LatencyStat(); late = 0; pressA = LatencyStat(); pressB = LatencyStat()
        return n
    }
}
