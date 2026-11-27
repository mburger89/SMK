// Boot-time stack-protector canary seed for nRF52840 (nrf52840dk and
// feather_nrf52840; see ports/common/StackGuard.swift for the why): four
// bytes from the RNG peripheral with bias correction (CONFIG.DERCEN), mixed
// with FICR DEVICEID[0..1] (0x10000060) and 16 words of uninitialised SRAM
// (`__end__`).
//
// Register facts (nrf52840.h, NRF_RNG at 0x4000D000): TASKS_START 0x000,
// TASKS_STOP 0x004, EVENTS_VALRDY 0x100, CONFIG 0x504 (bit 0 DERCEN), VALUE
// 0x508 (low byte). Runs from main() before mpsl_glue_init(), so MPSL/SDC do
// not exist yet. The SDC's own rand source (`smk_sdc_rand_poll` in
// ble_hid_sdc.c) later sets CONFIG, starts the RNG and clears VALRDY itself
// before each byte, so this leaves it as found: stopped, VALRDY cleared,
// CONFIG back at its reset value 0.
//
// Each bias-corrected byte takes up to ~0.7 ms; the wait is bounded and a
// timeout just skips that byte: the DEVICEID + SRAM mix still yields a
// nonzero per-device canary.

@Register(bitWidth: 32)
struct RngWord {
    @ReadWrite(bits: 0..<32, as: UInt32.self) var value: VALUE
}

@RegisterBlock
struct RngBlock {
    @RegisterBlock(offset: 0x000) var start: Register<RngWord>
    @RegisterBlock(offset: 0x004) var stop: Register<RngWord>
    @RegisterBlock(offset: 0x100) var valrdy: Register<RngWord>
    @RegisterBlock(offset: 0x504) var config: Register<RngWord>
    @RegisterBlock(offset: 0x508) var value: Register<RngWord>
}

private let nrfRng = RngBlock(unsafeAddress: 0x4000_D000)

@_extern(c, "__end__") nonisolated(unsafe) var smkSramNoiseStart: UInt8

// ~0.7 ms per byte at a few cycles per iteration on a 64 MHz core is ~15k
// iterations; this is ~15x that, per byte.
private let rngWaitLimit = 250_000

@c
@inline(never)
func smk_stack_guard_seed() -> UInt32 {
    var h: UInt32 = 0x811C_9DC5

    nrfRng.config.write { $0.value = 1 } // DERCEN: bias correction on
    nrfRng.start.write { $0.value = 1 }
    var word: UInt32 = 0
    var got = 0
    var byte = 0
    while byte < 4 {
        nrfRng.valrdy.write { $0.value = 0 }
        var spins = 0
        while nrfRng.valrdy.read().value == 0 && spins < rngWaitLimit { spins += 1 }
        if nrfRng.valrdy.read().value != 0 {
            word = (word << 8) | (nrfRng.value.read().value & 0xFF)
            got += 1
        }
        byte += 1
    }
    nrfRng.stop.write { $0.value = 1 }
    nrfRng.valrdy.write { $0.value = 0 }
    nrfRng.config.write { $0.value = 0 }
    if got > 0 { h = smkStackGuardMix(h, word) }

    h = smkStackGuardMixWords(h, address: 0x1000_0060, count: 2)
    let noise = UInt(bitPattern: withUnsafePointer(to: &smkSramNoiseStart) { UnsafeRawPointer($0) })
    h = smkStackGuardMixWords(h, address: noise, count: 16)
    return smkStackGuardFinish(h)
}
