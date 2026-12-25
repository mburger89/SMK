// Boot-time stack-protector canary seed for STM32WB55 (see
// ports/common/StackGuard.swift for the why): one word from the on-chip true
// RNG mixed with the 96-bit unique ID (UID_BASE 0x1FFF7590) and 16 words of
// uninitialised SRAM (symbol `end`).
//
// RNG facts (stm32wb55xx.h): RNG_BASE = AHB4PERIPH_BASE + 0x1000 =
// 0x58001000, CR 0x00 (RNGEN bit 2), SR 0x04 (DRDY bit 0, CECS bit 1, SECS
// bit 2, CEIS bit 5, SEIS bit 6), DR 0x08; peripheral clock RCC_AHB3ENR bit 18
// (RNGEN, ClockInit.swift's RCC_AHB3ENR). Its kernel clock is CLK48 (RCC_CCIPR
// RNGSEL = 00, the reset value, which this port never changes): CLK48SEL is
// also at its reset value 00 = HSI48, the same clock USB uses, which
// smk_clock_init() has already started and waited for. Nothing here touches
// CCIPR, HSI48 or CRS, so USB's clock is undisturbed.
//
// CPU2 sharing: the RNG is shared with CPU2 through hardware semaphore 0, and
// this code takes no semaphore, which is only sound while CPU2 is held in
// reset. That is now checked, not assumed: PWR_CR4.C2BOOT (bit 15,
// stm32wb55xx.h PWR_CR4_C2BOOT) is read first, and if it is already set (for
// example because a bootloader released CPU2 before jumping to this image,
// since WbMailbox.swift only sets it once BLE init starts, long after main() has
// stored the canary) the RNG word is skipped entirely, RNG clock and all, and
// the canary is the UID + SRAM mix alone. When C2BOOT is clear CPU1 owns the
// peripheral alone. The RNG is disabled and its clock gated off again before
// returning, leaving it as found for CPU2's own later use.
//
// Failure handling: the wait is bounded; on timeout or a clock/seed error
// flag the word is simply skipped and the UID + SRAM mix still yields a
// nonzero per-device canary.

@Register(bitWidth: 32)
struct RNG_CR {
    @ReadWrite(bits: 2..<3, as: Bool.self) var rngen: RNGEN
}

@Register(bitWidth: 32)
struct RNG_SR {
    @ReadOnly(bits: 0..<1, as: Bool.self) var drdy: DRDY
    @ReadOnly(bits: 1..<2, as: Bool.self) var cecs: CECS
    @ReadOnly(bits: 2..<3, as: Bool.self) var secs: SECS
    @ReadOnly(bits: 5..<6, as: Bool.self) var ceis: CEIS
    @ReadOnly(bits: 6..<7, as: Bool.self) var seis: SEIS
}

@Register(bitWidth: 32)
struct RNG_DR {
    @ReadOnly(bits: 0..<32, as: UInt32.self) var value: VALUE
}

@RegisterBlock
struct RNGBlock {
    @RegisterBlock(offset: 0x00) var cr: Register<RNG_CR>
    @RegisterBlock(offset: 0x04) var sr: Register<RNG_SR>
    @RegisterBlock(offset: 0x08) var dr: Register<RNG_DR>
}

private let rng = RNGBlock(unsafeAddress: 0x5800_1000)

@_extern(c, "end") nonisolated(unsafe) var smkSramNoiseStart: UInt8

// Generous: HSI48 is already running; the first word takes tens of
// microseconds, and an iteration is a few cycles.
private let rngWaitLimit = 200_000

@c
@inline(never)
func smk_stack_guard_seed() -> UInt32 {
    var h: UInt32 = 0x811C_9DC5

    // CPU2 already released: it may own the RNG (semaphore 0), so do not
    // touch it at all.
    if !pwr.cr4.read().c2boot {
        rcc.ahb3enr.modify { $0.rngen = true }
        _ = rcc.ahb3enr.read() // clock-enable read-back before touching the RNG
        rng.cr.modify { $0.rngen = true }
        var spins = 0
        while !rng.sr.read().drdy && spins < rngWaitLimit { spins += 1 }
        let sr = rng.sr.read()
        if sr.drdy && !sr.cecs && !sr.secs && !sr.ceis && !sr.seis {
            h = smkStackGuardMix(h, rng.dr.read().value)
        }
        rng.cr.modify { $0.rngen = false }
        rcc.ahb3enr.modify { $0.rngen = false }
    }

    h = smkStackGuardMixWords(h, address: 0x1FFF_7590, count: 3)
    let noise = UInt(bitPattern: withUnsafePointer(to: &smkSramNoiseStart) { UnsafeRawPointer($0) })
    h = smkStackGuardMixWords(h, address: noise, count: 16)
    return smkStackGuardFinish(h)
}
