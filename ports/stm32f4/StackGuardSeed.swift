// Boot-time stack-protector canary seed for STM32F411 (see
// ports/common/StackGuard.swift for the why). The F411 has no TRNG, so this
// is per-device-unique but NOT random: the 96-bit factory unique ID (RM0383
// section 29, base 0x1FFF7A10, confirmed by UID_BASE in cmsis-device-f4's
// stm32f411xe.h) mixed with 64 words of SRAM from the start of
// `._user_heap_stack` (symbol `end`), which the startup code neither copies
// into nor zeroes: after a power cycle that is uninitialised SRAM, after a
// warm reset it is whatever the previous run left. No cycle counter is mixed
// in: DWT/SysTick restart at zero, so main()-relative timing is deterministic.

@_extern(c, "end") nonisolated(unsafe) var smkSramNoiseStart: UInt8

@c
@inline(never)
func smk_stack_guard_seed() -> UInt32 {
    var h: UInt32 = 0x811C_9DC5
    h = smkStackGuardMixWords(h, address: 0x1FFF_7A10, count: 3)
    let noise = UInt(bitPattern: withUnsafePointer(to: &smkSramNoiseStart) { UnsafeRawPointer($0) })
    h = smkStackGuardMixWords(h, address: noise, count: 64)
    return smkStackGuardFinish(h)
}
