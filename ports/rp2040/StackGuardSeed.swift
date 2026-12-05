// Boot-time stack-protector canary seed for the RP2040 family (see
// ports/common/StackGuard.swift for the why). Before this, the canary was
// newlib-nano's fixed terminator constant 0xFF0A0000 (its `__stack_chk_init`
// constructor runs from .init_array and sets the guard whenever it is 0).
//
// Entropy: 64 samples of the ring oscillator's RANDOMBIT register (RP2040
// ROSC at 0x40060000, RANDOMBIT at +0x1C; RP2350 ROSC at 0x400E8000,
// RANDOMBIT at +0x20), one per `smkSettleDelay()` (>= 5 us, so consecutive
// samples are not the same oscillator phase), folded through the shared
// mixer. pico-sdk's `pico_rand` was the first choice but costs 1.4-1.8 KB of
// flash (get_rand_64 plus unique-id and timer plumbing), which trips the +2 %
// size gate on plain pico/pico2. The ROSC runs from reset on both chips and
// pico-sdk never stops it. The ROSC loop is a fixed 64 iterations with no
// hardware wait.
//
// RP2350 (pico2, pico2_w) additionally mixes in 6 raw words from the TRNG
// (0x400F0000), following pico_rand's capture sequence: decorrelators and
// health checks bypassed (TRNG_DEBUG_CONTROL all ones), source enabled, ISR
// cleared, wait for TRNG_BUSY = 0 (192 ROSC samples), read EHR_DATA0..5. The
// block is already out of reset: runtime_init_post_clock_resets() unresets
// every peripheral before main(). The wait is bounded; on a timeout the TRNG
// words are skipped and the ROSC samples alone seed the canary, so it is never
// weaker than on the RP2040 boards. The TRNG is left enabled and sampling,
// which is the state pico_rand itself leaves it in (it reconfigures on every
// capture); nothing in these builds links pico_rand anyway.

@Register(bitWidth: 32)
struct RoscRandomBit {
    @ReadOnly(bits: 0..<1, as: Bool.self) var randomBit: RANDOMBIT
}

@RegisterBlock
struct RoscRandomBlock {
    @RegisterBlock(offset: 0x0, stride: 4, count: 1) var word: RegisterArray<RoscRandomBit>
}

#if SMK_IS_RP2350
private let smkRoscRandomBitAddress: UInt = 0x400E_8020
#else
private let smkRoscRandomBitAddress: UInt = 0x4006_001C
#endif

#if SMK_IS_RP2350
@Register(bitWidth: 32)
struct TrngWord {
    @ReadWrite(bits: 0..<32, as: UInt32.self) var value: VALUE
}

@RegisterBlock
struct TrngBlock {
    @RegisterBlock(offset: 0x108) var rngIcr: Register<TrngWord>
    @RegisterBlock(offset: 0x114, stride: 4, count: 6) var ehrData: RegisterArray<TrngWord>
    @RegisterBlock(offset: 0x12C) var rndSourceEnable: Register<TrngWord>
    @RegisterBlock(offset: 0x130) var sampleCnt1: Register<TrngWord>
    @RegisterBlock(offset: 0x138) var debugControl: Register<TrngWord>
    @RegisterBlock(offset: 0x1B8) var busy: Register<TrngWord>
}

private let smkTrngWaitLimit = 200_000

/// Mix the 6 raw TRNG EHR words into `h`; unchanged if the wait times out.
@inline(never)
func smkTrngMix(_ h: UInt32) -> UInt32 {
    let trng = TrngBlock(unsafeAddress: 0x400F_0000)
    trng.sampleCnt1.write { $0.value = 0 }
    trng.debugControl.write { $0.value = 0xFFFF_FFFF }
    trng.rndSourceEnable.write { $0.value = 0xFFFF_FFFF }
    trng.rngIcr.write { $0.value = 0xFFFF_FFFF }
    var spins = 0
    while trng.busy.read().value != 0 && spins < smkTrngWaitLimit { spins += 1 }
    if trng.busy.read().value != 0 { return h }
    var acc = h
    var i = 0
    while i < 6 {
        acc = smkStackGuardMix(acc, trng.ehrData[i].read().value)
        i += 1
    }
    return acc
}
#endif

@c
@inline(never)
func smk_stack_guard_seed() -> UInt32 {
    let rosc = RoscRandomBlock(unsafeAddress: smkRoscRandomBitAddress)
    var h: UInt32 = 0x811C_9DC5
    var acc: UInt32 = 0
    var i = 0
    while i < 64 {
        acc = (acc << 1) | (rosc.word[0].read().randomBit ? 1 : 0)
        if i & 31 == 31 {
            h = smkStackGuardMix(h, acc)
            acc = 0
        }
        smkSettleDelay()
        i += 1
    }
#if SMK_IS_RP2350
    h = smkTrngMix(h)
#endif
    return smkStackGuardFinish(h)
}
