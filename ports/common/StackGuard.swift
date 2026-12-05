// Stack-protector canary seeding, shared by the hand-rolled ARM ports
// (nrf52840, stm32f4, stm32wb, samd21).
//
// Swift's stack protector compares against `__stack_chk_guard`. newlib-nano's
// libc_a-stack_protector.o defines it as a plain `.bss` word (value 0) and its
// `__stack_chk_init` constructor (which would set it to a fixed 0xFF0A0000 if
// it were zero) is never linked or called on these ports, so before this code
// the canary was a constant 0. Each port's C `main()` now stores
// `smk_stack_guard_seed()` into `__stack_chk_guard` before the first Swift
// call that could hold a protected frame across the write (see
// platform_glue.c; main is C, which these ports compile without
// -fstack-protector).
//
// This file holds only the entropy-agnostic part: word reads through
// swift-mmio (volatile, so the optimiser cannot fold uninitialised-SRAM or
// device-ID reads away) and the mixing/finishing functions. The per-port
// `@c func smk_stack_guard_seed() -> UInt32` collects the entropy.
//
// Quality: ports with a hardware RNG (nrf52840, stm32wb) get a random word
// mixed with the device ID; ports without (stm32f4, samd21) get a
// per-device-unique, NOT cryptographically random, value: the factory unique
// ID mixed with whatever power-on garbage sits in SRAM the startup code never
// touches. The latter is a canary against accidental/unaided overflows, not
// against an attacker who can read the ID.

@Register(bitWidth: 32)
struct StackGuardWord {
    @ReadWrite(bits: 0..<32, as: UInt32.self) var value: VALUE
}

/// Up to 64 consecutive 32-bit words at an address (device ID, SRAM noise).
@RegisterBlock
struct StackGuardWords {
    @RegisterBlock(offset: 0x0, stride: 4, count: 64) var words: RegisterArray<StackGuardWord>
}

/// Fold one word into the running hash (multiply-xorshift; not a secure hash).
@inline(__always)
func smkStackGuardMix(_ h: UInt32, _ w: UInt32) -> UInt32 {
    var x = (h ^ w) &* 0x9E37_79B1
    x ^= x >> 15
    x = x &* 0x85EB_CA6B
    x ^= x >> 13
    return x
}

/// Mix `count` (<= 64) words starting at `address` into `h`.
@inline(never)
func smkStackGuardMixWords(_ h: UInt32, address: UInt, count: Int) -> UInt32 {
    let block = StackGuardWords(unsafeAddress: address)
    var acc = h
    var i = 0
    while i < count {
        acc = smkStackGuardMix(acc, block.words[i].read().value)
        i += 1
    }
    return acc
}

/// Terminator-canary convention: lowest byte zero (a C string overflow cannot
/// write it through), and never zero overall.
func smkStackGuardFinish(_ h: UInt32) -> UInt32 {
    let g = h & 0xFFFF_FF00
    return g == 0 ? 0x5A5A_5A00 : g
}
