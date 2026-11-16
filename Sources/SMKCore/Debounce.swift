/// Sample counts are at `smkScanPeriodUs` (1 ms for `.eager`).
struct DebouncePolicy {
    var pressSamples: UInt8
    var releaseSamples: UInt8
    /// Samples after any stable transition during which raw input is
    /// ignored (absorbs contact bounce; a press during lockout is deferred,
    /// not lost -- a still-pressed key counts normally once it ends).
    var lockoutSamples: UInt8

    /// The original behaviour: N agreeing samples in both directions.
    static func symmetric(samples: UInt8 = 5) -> DebouncePolicy {
        DebouncePolicy(pressSamples: samples, releaseSamples: samples, lockoutSamples: 0)
    }

    /// Eager press (2 samples, so a single-sample ghost is still rejected),
    /// 5-sample release, 5-sample lockout. For a 1 ms scan period.
    static let eager = DebouncePolicy(pressSamples: 2, releaseSamples: 5, lockoutSamples: 5)
}

struct DebouncedMatrix {
    private let totalKeys: Int
    private let policy: DebouncePolicy

    // Fixed-size inline state (KeyBitset.capacity positions) so a debounce
    // pass never touches the heap.
    private var counters: InlineArray<256, UInt8> = .init(repeating: 0)
    private var lockout: InlineArray<256, UInt8> = .init(repeating: 0)
    private var stableState = KeyBitset()

    init(totalKeys: Int, policy: DebouncePolicy = .symmetric()) {
        self.totalKeys = min(totalKeys, KeyBitset.capacity)
        self.policy = policy
    }

    mutating func update(rawScan: KeyBitset) -> KeyBitset {
        for i in 0..<totalKeys {
            if lockout[i] > 0 {
                lockout[i] -= 1
                counters[i] = 0
                continue
            }
            if rawScan[i] != stableState[i] {
                counters[i] += 1
                let needed = stableState[i] ? policy.releaseSamples : policy.pressSamples
                if counters[i] >= needed {
                    stableState[i] = rawScan[i]
                    counters[i] = 0
                    lockout[i] = policy.lockoutSamples
                }
            } else {
                counters[i] = 0
            }
        }
        return stableState
    }
}
