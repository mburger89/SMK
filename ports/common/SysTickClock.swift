// A real millisecond / microsecond clock for the Cortex-M ports that have none
// (nrf52840dk, feather_nrf52840, stm32f4, stm32wb, samd21): the architectural
// SysTick timer, identical on all of them. SysTick interrupts every 1 ms and
// bumps `smkTickMs`; `smk_now_us()` adds the down-counter for the sub-ms part.
//
// Not DWT CYCCNT (absent on Cortex-M0+ SAMD21, and wraps at 44 s at 96 MHz so a
// /MHz microsecond value would be discontinuous), and no per-port hardware
// timer (four implementations of one thing, and MPSL owns RTC0/TIMER0 on nRF).
//
// Everything shared with the ISR or the timer is read through swift-mmio
// registers, so each access is a real volatile load/store: a plain Swift global
// would be hoisted out of `smk_now_us()`'s retry loop (the same class of bug
// `tools/build_all.sh --check-polls` exists for; `smk_now_us` is listed in
// tools/poll_functions.txt). `smkCpuMHz` is each port's GPIORegisters.swift
// constant (also used by the matrix settle delay).

// One whole 32-bit word. Multi-bit fields stay unprojected (swift-mmio 0.1.1).
@Register(bitWidth: 32)
struct SysTickWord {
    @ReadWrite(bits: 0..<32, as: UInt32.self) var value: VALUE
}

// SysTick: CSR 0xE000E010 (bit0 ENABLE, bit1 TICKINT, bit2 CLKSOURCE=core),
// RVR 0xE000E014, CVR 0xE000E018.
@RegisterBlock
struct SysTickBlock {
    @RegisterBlock(offset: 0x0) var csr: Register<SysTickWord>
    @RegisterBlock(offset: 0x4) var rvr: Register<SysTickWord>
    @RegisterBlock(offset: 0x8) var cvr: Register<SysTickWord>
}

// SCB->ICSR 0xE000ED04, PENDSTSET = bit 26 (SysTick exception pending).
@RegisterBlock
struct SysTickIcsrBlock {
    @RegisterBlock(offset: 0x0) var icsr: Register<SysTickWord>
}

// SCB->SHPR3 0xE000ED20: bits 31:24 are the SysTick exception priority (PendSV
// below it). The architecture resets it to 0, the highest priority; on nRF52
// that would preempt MPSL's radio-timing interrupts (it reserves priorities
// 0, 1 and 4 for itself), and the ISR only bumps a counter, so make it the
// lowest. smk_now_us() tolerates a late ISR (see its PENDSTSET handling).
@RegisterBlock
struct SysTickShprBlock {
    @RegisterBlock(offset: 0x0) var shpr3: Register<SysTickWord>
}

// The millisecond counter, accessed only through `smkTickReg` below.
@RegisterBlock
struct SysTickCounterBlock {
    @RegisterBlock(offset: 0x0) var ms: Register<SysTickWord>
}

private let sysTick = SysTickBlock(unsafeAddress: 0xE000E010)
private let sysTickShpr = SysTickShprBlock(unsafeAddress: 0xE000ED20)
private let sysTickIcsr = SysTickIcsrBlock(unsafeAddress: 0xE000ED04)

private var smkTickMs: UInt32 = 0

// Volatile view of `smkTickMs`: the address of a global is a link-time constant.
private var smkTickReg: SysTickCounterBlock {
    SysTickCounterBlock(unsafeAddress: withUnsafeMutablePointer(to: &smkTickMs) { UInt(bitPattern: $0) })
}

private let sysTickReload: UInt32 = smkCpuMHz * 1000 - 1   // max 96000 - 1, under the 24-bit limit

@c
func smk_systick_start() {
    sysTickShpr.shpr3.modify { $0.value |= 0xFF00_0000 }
    sysTick.rvr.write { $0.value = sysTickReload }
    sysTick.cvr.write { $0.value = 0 }          // any write clears the counter
    sysTick.csr.write { $0.value = 0b111 }      // core clock, interrupt on, enable
}

// Overrides the weak default in each port's startup file.
@c
func SysTick_Handler() {
    let t = smkTickReg
    t.ms.write { $0.value = t.ms.read().value &+ 1 }
}

@c
func smk_now_ms() -> UInt32 {
    smkTickReg.ms.read().value
}

@c
func smk_now_us() -> UInt32 {
    var m1: UInt32
    var v: UInt32
    var pending: Bool
    var m2: UInt32
    repeat {
        m1 = smkTickReg.ms.read().value
        v = sysTick.cvr.read().value
        pending = sysTickIcsr.icsr.read().value & (1 << 26) != 0
        m2 = smkTickReg.ms.read().value
    } while m1 != m2
    // The counter wrapped but the ISR has not run yet: count that millisecond now.
    let ms = m1 &+ ((pending && v > sysTickReload / 2) ? 1 : 0)
    return ms &* 1000 &+ (sysTickReload &+ 1 &- v) / smkCpuMHz
}
