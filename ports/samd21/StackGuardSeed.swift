// Boot-time stack-protector canary seed for SAMD21 (see
// ports/common/StackGuard.swift for the why). The SAMD21 has no TRNG, so this
// is per-device-unique but NOT random: the 128-bit serial number (words at
// 0x0080A00C and 0x0080A040/44/48, per the datasheet's "Serial Number"
// section; the range is inside the readable NVM aux area, whose base is
// NVMCTRL_AUX3_ADDRESS 0x0080A000 in the DFP) mixed with 64 words of SRAM
// from `__smk_heap_start` (the heap above the stack, which neither the startup
// code nor the stack ever touches before main; the UF2 bootloader's leftovers
// and power-on garbage are the "entropy"). No cycle counter: Cortex-M0+ has no
// DWT and SysTick is not running yet.

@_extern(c, "__smk_heap_start") nonisolated(unsafe) var smkSramNoiseStart: UInt8

@c
@inline(never)
func smk_stack_guard_seed() -> UInt32 {
    var h: UInt32 = 0x811C_9DC5
    h = smkStackGuardMixWords(h, address: 0x0080_A00C, count: 1)
    h = smkStackGuardMixWords(h, address: 0x0080_A040, count: 3)
    let noise = UInt(bitPattern: withUnsafePointer(to: &smkSramNoiseStart) { UnsafeRawPointer($0) })
    h = smkStackGuardMixWords(h, address: noise, count: 64)
    return smkStackGuardFinish(h)
}
