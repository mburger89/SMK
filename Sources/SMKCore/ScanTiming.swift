// Scan-loop timing: one source for the period, the ms -> scans conversion,
// the wall-clock constants that used to be hidden scan counts, the BLE
// connection-parameter request, and the pacer that keeps the period steady.
// Pure: the caller supplies the time. See
// docs/superpowers/specs/2026-11-16-key-latency-design.md.

// The scan period. ESP32-C6 keeps its historical 10 ms tick (and the
// symmetric 5-sample debounce) unless built with CONFIG_SMK_FAST_SCAN;
// every ARM port scans at 1 ms (their old pacing was an uncalibrated busy
// loop, so there is no behaviour to preserve). The host test build defines
// neither flag and gets 1 ms.
#if SMK_TARGET_ESP32C6 && !SMK_FAST_SCAN
let smkScanPeriodUs: UInt32 = 10_000
#else
let smkScanPeriodUs: UInt32 = 1000
#endif
let smkScanPeriodMs: Int = Int(smkScanPeriodUs) / 1000

/// True when the loop runs at 1 ms: only then is the eager-press debounce
/// policy used (its sample counts are tuned for a 1 ms period).
let smkScanIsFast: Bool = smkScanPeriodUs <= 1000

/// Whole scans in `ms` milliseconds, rounded up, at least 1.
func smkScans(forMs ms: Int, periodUs: UInt32 = smkScanPeriodUs) -> Int {
    max(1, (ms * 1000 + Int(periodUs) - 1) / Int(periodUs))
}

let smkFactoryResetHoldMs = 1000
let smkBatteryPollIntervalMs = 20_000
/// A macro keystroke or text character is held at least this long in
/// wall-clock terms, whatever the scan period.
let smkMacroMinHoldMs = 10

// BLE connection parameters to request after connect (D6 in the design).
// Units: interval 1.25 ms, timeout 10 ms. 7.5-15 ms interval, peripheral
// latency 4, 5 s supervision timeout (> 2 * (1 + 4) * 15 ms).
let smkBleConnItvlMin: UInt16 = 6
let smkBleConnItvlMax: UInt16 = 12
let smkBleConnLatency: UInt16 = 4
let smkBleSupervisionTimeout: UInt16 = 500

/// Millisecond-clock compensation from a free-running 32-bit cycle counter
/// (Cortex-M4 DWT CYCCNT), used by `ports/common/SysTickClock.swift`.
///
/// State is `(ms, last)`: `ms` whole milliseconds credited so far and `last`,
/// the counter value at the moment the `ms`-th millisecond boundary passed
/// (always advanced by exact multiples of `cyclesPerMs`, so the remainder is
/// kept and nothing drifts). True elapsed time is therefore
/// `ms * 1000 us + (now - last) / MHz`.
///
/// Invariants: credits are never negative (monotonic) and `last` only moves by
/// what was credited (no double counting). All subtractions wrap, so the
/// counter wrapping is harmless as long as no more than 2^32 cycles pass
/// between two credits (67 s at 64 MHz, 45 s at 96 MHz, 134 s at 32 MHz).
func smkCreditMs(now: UInt32, last: UInt32, cyclesPerMs: UInt32) -> (ms: UInt32, last: UInt32) {
    let n = (now &- last) / cyclesPerMs
    return (n, last &+ n &* cyclesPerMs)
}

/// Microseconds on the credited-ms timeline, including the not-yet-credited
/// part (a tick pending or delayed by a stall). Wraps like the ms count does.
func smkMicros(ms: UInt32, now: UInt32, last: UInt32, mhz: UInt32) -> UInt32 {
    ms &* 1000 &+ (now &- last) / mhz
}

/// Whole milliseconds including the not-yet-credited part.
func smkMillis(ms: UInt32, now: UInt32, last: UInt32, cyclesPerMs: UInt32) -> UInt32 {
    ms &+ (now &- last) / cyclesPerMs
}

/// Paces a loop to a fixed period from a free-running wrapping microsecond
/// clock. All arithmetic is wrap-safe.
struct ScanPacer {
    let periodUs: UInt32
    private var nextStart: UInt32

    init(periodUs: UInt32, now: UInt32) {
        self.periodUs = periodUs
        self.nextStart = now &+ periodUs
    }

    /// Microseconds still to wait before the next scan may start; 0 means
    /// start now (and advances the deadline). Late by less than half a
    /// period keeps the rate; late by half a period or more resyncs from
    /// `now`. Never produces a catch-up burst: back-to-back scans would
    /// shorten the debounce lockout in wall-clock terms.
    mutating func remainingUs(now: UInt32) -> UInt32 {
        let delta = Int32(bitPattern: nextStart &- now)
        if delta > 0 { return UInt32(delta) }
        let late = UInt32(bitPattern: 0 &- delta)
        if late < periodUs / 2 {
            nextStart = nextStart &+ periodUs
        } else {
            nextStart = now &+ periodUs
        }
        return 0
    }
}

/// "BLE conn: itvl=7.50 ms lat=4" for a negotiated connection (interval in
/// 1.25 ms units), NUL-terminated ASCII. Hand-formatted: the log sinks take C
/// strings and Embedded Swift string interpolation allocates. Returns the
/// length without the NUL.
func formatBleConnLine(interval: UInt16, latency: UInt16, into line: inout InlineArray<48, UInt8>) -> Int {
    var n = 0
    func put(_ s: StaticString) {
        s.withUTF8Buffer { for b in $0 where n < 44 { line[n] = b; n += 1 } }
    }
    func num(_ v: UInt32, minDigits: Int = 1) {
        var digits = InlineArray<10, UInt8>(repeating: 0)
        var d = 0
        var x = v
        repeat { digits[d] = UInt8(48 + x % 10); x /= 10; d += 1 } while x > 0 || d < minDigits
        while d > 0 && n < 44 { d -= 1; line[n] = digits[d]; n += 1 }
    }
    let hundredths = UInt32(interval) * 125
    put("BLE conn: itvl=")
    num(hundredths / 100)
    put(".")
    num(hundredths % 100, minDigits: 2)
    put(" ms lat=")
    num(UInt32(latency))
    line[n] = 0
    return n
}
