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
// pico-sdk never stops it. A fixed 64-iteration loop: no hardware wait, so
// nothing for tools/poll_functions.txt.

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
    return smkStackGuardFinish(h)
}
