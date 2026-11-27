// A real millisecond / microsecond clock for the Cortex-M ports that have none
// (nrf52840dk, feather_nrf52840, stm32f4, stm32wb, samd21): the architectural
// SysTick timer, identical on all of them. SysTick interrupts every 1 ms and
// bumps `smkTickMs`; `smk_now_us()` adds the down-counter for the sub-ms part.
//
// Cortex-M4 ports (nrf52840, stm32f4, stm32wb) additionally use DWT CYCCNT to
// make the clock survive stalls: when a flash erase/program stalls the core, or
// interrupts stay masked for more than 1 ms, SysTick's single pending bit loses
// ticks. The ISR therefore credits the whole milliseconds of cycles elapsed
// since the last credit (`smkCreditMs`, host-tested) instead of adding 1, and
// `smk_now_us()` is `ms * 1000 + (CYCCNT - lastCyc) / MHz`, exact and monotonic
// even while a tick is overdue. Limit: CYCCNT is 32-bit, so no more than 2^32
// cycles (67 s at 64 MHz, 45 s at 96 MHz) may pass between two ISR credits.
// SAMD21 (Cortex-M0+) has no DWT: it keeps the plain tick count and still loses
// time over a stall (compile-time branch on SMK_TARGET_SAMD21, no DWT reference).
// No per-port hardware timer (four implementations of one thing, and MPSL owns
// RTC0/TIMER0 on nRF).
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

#if !SMK_TARGET_SAMD21
// DEMCR 0xE000EDFC bit 24 TRCENA (enables the DWT block). DWT: CTRL 0xE0001000
// bit 0 CYCCNTENA, CYCCNT 0xE0001004. Cortex-M4's DWT has no lock access
// register (that is a Cortex-M7 thing), so nothing to unlock.
@RegisterBlock
struct DemcrBlock {
    @RegisterBlock(offset: 0x0) var demcr: Register<SysTickWord>
}

@RegisterBlock
struct DwtBlock {
    @RegisterBlock(offset: 0x0) var ctrl: Register<SysTickWord>
    @RegisterBlock(offset: 0x4) var cyccnt: Register<SysTickWord>
}

private let demcrReg = DemcrBlock(unsafeAddress: 0xE000EDFC)
private let dwt = DwtBlock(unsafeAddress: 0xE0001000)

// Cycle count at the last credited millisecond boundary, and whether CYCCNT
// actually counts (else the ISR falls back to +1 per tick).
private var smkLastCyc: UInt32 = 0
private var smkCycValid: UInt32 = 0

private var smkLastCycReg: SysTickCounterBlock {
    SysTickCounterBlock(unsafeAddress: withUnsafeMutablePointer(to: &smkLastCyc) { UInt(bitPattern: $0) })
}
private var smkCycValidReg: SysTickCounterBlock {
    SysTickCounterBlock(unsafeAddress: withUnsafeMutablePointer(to: &smkCycValid) { UInt(bitPattern: $0) })
}

private let cyclesPerMs: UInt32 = smkCpuMHz * 1000
#endif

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
#if !SMK_TARGET_SAMD21
    demcrReg.demcr.modify { $0.value |= 1 << 24 }
    dwt.cyccnt.write { $0.value = 0 }
    dwt.ctrl.modify { $0.value |= 1 }
    // Check the counter really runs (a part without CYCCNT reads 0 forever).
    var spins = 0
    while dwt.cyccnt.read().value == 0 && spins < 1000 { spins += 1 }
    if dwt.cyccnt.read().value != 0 {
        smkCycValidReg.ms.write { $0.value = 1 }
    }
    // Captured before SysTick is enabled, so the first ISR sees >= 1 ms elapsed.
    smkLastCycReg.ms.write { $0.value = dwt.cyccnt.read().value }
#endif
    sysTickShpr.shpr3.modify { $0.value |= 0xFF00_0000 }
    sysTick.rvr.write { $0.value = sysTickReload }
    sysTick.cvr.write { $0.value = 0 }          // any write clears the counter
    sysTick.csr.write { $0.value = 0b111 }      // core clock, interrupt on, enable
}

// Overrides the weak default in each port's startup file.
@c
func SysTick_Handler() {
    let t = smkTickReg
#if SMK_TARGET_SAMD21
    t.ms.write { $0.value = t.ms.read().value &+ 1 }
#else
    if smkCycValidReg.ms.read().value == 0 {
        t.ms.write { $0.value = t.ms.read().value &+ 1 }
        return
    }
    let l = smkLastCycReg
    let c = smkCreditMs(now: dwt.cyccnt.read().value, last: l.ms.read().value, cyclesPerMs: cyclesPerMs)
    l.ms.write { $0.value = c.last }
    t.ms.write { $0.value = t.ms.read().value &+ c.ms }
#endif
}

#if !SMK_TARGET_SAMD21
// A consistent (ms, lastCyc, CYCCNT) triple: an ISR running between the reads
// changes `ms` (or credited nothing), so a stable `ms` means the three belong
// together. The retry loop is volatile (swift-mmio) and pinned by --check-polls.
@inline(__always)
private func smkClockSnapshot() -> (ms: UInt32, last: UInt32, cyc: UInt32, valid: Bool) {
    var ms1: UInt32
    var last: UInt32
    var cyc: UInt32
    var valid: UInt32
    var ms2: UInt32
    repeat {
        ms1 = smkTickReg.ms.read().value
        last = smkLastCycReg.ms.read().value
        valid = smkCycValidReg.ms.read().value
        cyc = dwt.cyccnt.read().value
        ms2 = smkTickReg.ms.read().value
    } while ms1 != ms2
    return (ms1, last, cyc, valid != 0)
}
#endif

// Not inlined: its callers' timeout loops (e.g. stm32wb hsem_lock) are --check-polls
// pinned and must stay a call plus a backward branch.
@c
@inline(never)
func smk_now_ms() -> UInt32 {
#if !SMK_TARGET_SAMD21
    let s = smkClockSnapshot()
    if s.valid {
        return smkMillis(ms: s.ms, now: s.cyc, last: s.last, cyclesPerMs: cyclesPerMs)
    }
    return s.ms
#else
    smkTickReg.ms.read().value
#endif
}

@c
func smk_now_us() -> UInt32 {
#if !SMK_TARGET_SAMD21
    let s = smkClockSnapshot()
    if s.valid {
        return smkMicros(ms: s.ms, now: s.cyc, last: s.last, mhz: smkCpuMHz)
    }
#endif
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
