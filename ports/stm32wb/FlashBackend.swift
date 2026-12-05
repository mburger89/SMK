// Flash backend for STM32WB55 (NUCLEO-WB55RG): the runtime keymap store (one
// 4 KB page) and, through ports/common/BtstackFlashBank.swift, the two BLE
// bond banks. Both live in a 12 KB region reserved in the linker script
// (STM32WB55RGVx_FLASH.ld):
//   0x0806D000 page 109  bond bank 0   __smk_bond_store_start
//   0x0806E000 page 110  bond bank 1
//   0x0806F000 page 111  keymap        __smk_keymap_store_start
// Design: docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md 4.4.3.
//
// The WB55 shares its flash with CPU2 (the radio coprocessor), which also
// erases and programs it. This file is re-derived from register facts (the
// header definitions in cmsis-device-wb, BTstack's vendored BSD-3 HAL for the
// KEYR/CR sequences, and ST's published sharing protocol as documented in
// Release_Notes/application notes): no ST SLA0044 source is copied.
//
// Protocol, per op group (a run of page erases, or a run of double words):
//   HSEM clock on; (once, after CPU2 is READY) SHCI SetFlashActivityControl
//   (SEM7), else stay in the default PES mode; take semaphore 2 (flash
//   ownership); wait idle; clear SR errors; unlock; for an erase,
//   SHCI EraseActivity(ON).
//   per unit: >= 5 us gap; wait PESD = 0; PRIMASK off; in SEM7 mode take
//   semaphore 7 (else restore PRIMASK and retry); wait idle; ONE page erase
//   or ONE double word; release semaphore 7; PRIMASK restore; check SR.
//   end: wait idle, flush I/D caches, EraseActivity(OFF), lock, release SEM2.
// PRIMASK is held only around a single unit (~22 ms per page, ~82 us per
// double word) because CPU1 stalls on its own flash fetches meanwhile. The
// waits on hardware state (semaphores 2 and 7, PESD) have a 1-2 s timeout, and
// a timeout before an op starts leaves that unit untouched, so a failed
// COMMIT keeps the old keymap. The two SHCI calls (SetFlashActivityControl,
// EraseActivity) are bounded to 2 s each by the strong shci_cmd_resp_wait in
// ble_hid_wb.c (as is SHCI_C2_BLE_Init). On such a timeout CPU2 is latched
// "unresponsive" (smk_wb_cpu2_unresponsive) and every later erase/program run
// is refused (returns false, the store keeps its old keymap) WITHOUT sending
// any further SHCI command: a late answer from CPU2 to the timed-out command
// would otherwise be taken for the answer to the next one. A run that hits
// the timeout itself releases what it took and fails.
//
// Until CPU2 is READY (smk_wb_cpu2_ready), no radio runs: the SHCI and SEM7
// steps are skipped and only semaphore 2 is taken. That is the case for the
// first-boot bond-bank erase inside init_ble_hid.

// Linker symbols (STM32WB55RGVx_FLASH.ld). Only their addresses are used.
@_extern(c, "__smk_keymap_store_start") nonisolated(unsafe) var smkKeymapStoreStartSymbol: UInt8
@_extern(c, "__smk_keymap_store_end") nonisolated(unsafe) var smkKeymapStoreEndSymbol: UInt8
@_extern(c, "__smk_bond_store_start") nonisolated(unsafe) var smkBondStoreStartSymbol: UInt8
@_extern(c, "__smk_bond_store_end") nonisolated(unsafe) var smkBondStoreEndSymbol: UInt8

@_extern(c, "smk_isb")
func smk_isb()

@_extern(c, "smk_wb_cpu2_ready")
func smk_wb_cpu2_ready() -> Int32

@_extern(c, "smk_wb_cpu2_unresponsive")
func smk_wb_cpu2_unresponsive() -> Int32

// shci.h: SHCI_CmdStatus_t, SHCI_EraseActivity_t and
// SHCI_C2_SET_FLASH_ACTIVITY_CONTROL_Source_t are 1-byte enums (short enums,
// like every ARM-target enum here); SHCI_Success == 0.
@_extern(c, "SHCI_C2_FLASH_EraseActivity")
func SHCI_C2_FLASH_EraseActivity(_ activity: UInt8) -> UInt8

@_extern(c, "SHCI_C2_SetFlashActivityControl")
func SHCI_C2_SetFlashActivityControl(_ source: UInt8) -> UInt8

private let shciEraseActivityOff: UInt8 = 0
private let shciEraseActivityOn: UInt8 = 1
private let shciFlashActivityControlSem7: UInt8 = 1

private let flashKey1: UInt32 = 0x4567_0123
private let flashKey2: UInt32 = 0xCDEF_89AB
private let crPg: UInt32 = 1 << 0
private let crPer: UInt32 = 1 << 1
private let crPnbShift: UInt32 = 3
private let crStrt: UInt32 = 1 << 16
private let crLock: UInt32 = 1 << 31
// SR: EOP 0 (cleared, not an error), OPERR 1, PROGERR 3, WRPERR 4, PGAERR 5,
// SIZERR 6, PGSERR 7, MISERR 8, FASTERR 9, RDERR 14, OPTVERR 15 (write 1 to clear).
private let srClearMask: UInt32 = 0x0000_C3FB
private let srErrorMask: UInt32 = 0x0000_43FA
private let eccrEccd: UInt32 = 1 << 31
private let eccrEcccie: UInt32 = 1 << 24
// ECCR.SYSF_ECC: the failing address is in system flash, not user flash.
private let eccrSysf: UInt32 = 1 << 20
private let eccrAddrMask: UInt32 = 0x1_FFFF

private let flashBase: Int = 0x0800_0000
private let flashEnd: Int = 0x0810_0000
private let page: Int = 0x1000
// Where this port's linker script reserves storage (pages 109-111). A symbol
// outside this window disables the backend instead of erasing it.
private let storageWindowStart: Int = 0x0806_D000
private let storageWindowEnd: Int = 0x0807_0000

private let hsemCoreIdCpu1: UInt32 = 0x4 << 8
private let hsemLocked: UInt32 = (1 << 31) | hsemCoreIdCpu1
private let hsemSemFlash: Int = 2   // flash ownership
private let hsemSemCpu2Block: Int = 7 // CPU2 blocks flash requests
private let timeoutMs: UInt32 = 2000
private let sem2TimeoutMs: UInt32 = 1000

// HSEM: base AHB4PERIPH_BASE + 0x1400. R[n] @ 4n (2-step lock / release by
// write), RLR[n] @ 0x80 + 4n (1-step lock: the read returns LOCK | COREID
// when this core got it).
@RegisterBlock
struct WBHSEM {
    @RegisterBlock(offset: 0x00, stride: 4, count: 32) var r: RegisterArray<GPIOWord>
    @RegisterBlock(offset: 0x80, stride: 4, count: 32) var rlr: RegisterArray<GPIOWord>
}
private let hsem = WBHSEM(unsafeAddress: 0x5800_1400)

// --- NMI: flash ECC double error --------------------------------------------
// A torn double word (power loss mid-program) reads back with an
// uncorrectable ECC error, which raises ECCR.ECCD and an NMI. The startup
// file's weak NMI_Handler is an infinite loop, so one torn word in a bond
// bank would hang every boot inside init_ble_hid. This strong handler only
// records the address and clears the flag; FlashBackend.withContents then
// erases that page and reads it again.
nonisolated(unsafe) private var smkEccHit: Bool = false
nonisolated(unsafe) private var smkEccAddress: Int = 0

@c
func NMI_Handler() {
    let eccr = flash.eccr.read().value
    if eccr & eccrEccd != 0 && eccr & eccrSysf == 0 {
        // ADDR_ECC is the double-word address: 17 bits x 8 B = 1 MB (hardware check H6).
        let address = flashBase + Int(eccr & eccrAddrMask) * 8
        // Only a tear inside our own storage window is recoverable. A double
        // error in code or rodata must not be silently resumed.
        if address >= storageWindowStart && address < storageWindowEnd {
            smkEccAddress = address
            smkEccHit = true
            flash.eccr.write { $0.value = eccrEccd | (eccr & eccrEcccie) } // write 1 to clear ECCD
            return
        }
    }
    // Any other NMI source (or an ECC error elsewhere) keeps the startup
    // file's behaviour.
    while true {}
}

// --- busy-waits (own symbols for tools/build_all.sh --check-polls) ----------

// BSY or CFGBSY set. Hardware-bounded (nothing else touches the flash while
// semaphore 2 is held), so no timeout: it also runs under PRIMASK, where the
// SysTick clock is frozen.
@c
@inline(never)
func smk_stm32wb_flash_wait_idle() {
    while true {
        let sr = flash.sr.read()
        if !sr.bsy && !sr.cfgbsy { return }
    }
}

// PESD: CPU2 suspended flash access (it needs the RF slot). Returns 1 once
// clear, 0 on timeout. Must run outside PRIMASK (it reads the SysTick clock).
@c
@inline(never)
func smk_stm32wb_flash_wait_not_suspended(_ timeout: UInt32) -> Int32 {
    let start = smk_now_ms()
    // The loop condition is the (backward, conditional) exit test, which is
    // what --check-polls looks for.
    while flash.sr.read().pesd && smk_now_ms() &- start < timeout {}
    return flash.sr.read().pesd ? 0 : 1
}

// 1-step lock on a hardware semaphore: spin until the read-lock returns
// LOCK | COREID(CPU1) or `timeout` ms pass. With timeout 0 it is one attempt
// (the SEM7 try under PRIMASK, where the clock is frozen).
@c
@inline(never)
func smk_stm32wb_hsem_lock(_ sem: UInt32, _ timeout: UInt32) -> Int32 {
    let start = smk_now_ms()
    var locked = false
    repeat {
        locked = hsem.rlr[Int(sem)].read().value == hsemLocked
        if !locked { smk_isb() } // a real call keeps the retry a plain backward branch
    } while !locked && smk_now_ms() &- start < timeout
    return locked ? 1 : 0
}

private func hsemRelease(_ sem: Int) {
    hsem.r[sem].write { $0.value = hsemCoreIdCpu1 }
}

// --- flash register sequences ------------------------------------------------

nonisolated(unsafe) private var activityControlTried = false
nonisolated(unsafe) private var sem7Mode = false

private func flashUnlock() {
    if flash.cr.read().value & crLock != 0 {
        flash.keyr.write { $0.value = flashKey1 }
        flash.keyr.write { $0.value = flashKey2 }
    }
}

private func flashLock() {
    flash.cr.modify { $0.value |= crLock }
}

// Stale cached lines would make reads after an erase/program lie. ICRST and
// DCRST may only be written while the matching cache is off.
private func flushCaches() {
    flash.acr.modify { $0.icen = false; $0.dcen = false }
    flash.acr.modify { $0.icrst = true; $0.dcrst = true }
    flash.acr.modify { $0.icrst = false; $0.dcrst = false }
    flash.acr.modify { $0.icen = true; $0.dcen = true }
}

private func flashErrorsClear() -> Bool {
    flash.srRaw.read().value & srErrorMask == 0
}

/// One erase or program run. `begin` takes the flash; `unitStart`/`unitEnd`
/// bracket exactly one page or double word; `end` gives everything back.
private struct FlashGroup {
    let erase: Bool
    let cpu2: Bool // CPU2 READY when the group began

    static func begin(erase: Bool) -> FlashGroup? {
        // A CPU2 that once failed to answer is never talked to again (see the
        // header comment), so no flash run may start: with SEM7 mode unknown
        // and CPU2 possibly mid-operation it would not be safe either.
        guard smk_wb_cpu2_unresponsive() == 0 else { return nil }
        rcc.ahb3enr.modify { $0.hsemen = true }
        _ = rcc.ahb3enr.read()
        let cpu2 = smk_wb_cpu2_ready() != 0
        if cpu2 && !activityControlTried {
            activityControlTried = true
            // SEM7 is preferred: CPU1 never starts an op CPU2 has not cleared.
            // Anything but SHCI_Success leaves the default PES mode (R4).
            sem7Mode = SHCI_C2_SetFlashActivityControl(shciFlashActivityControlSem7) == 0
            if smk_wb_cpu2_unresponsive() != 0 { return nil }
        }
        guard smk_stm32wb_hsem_lock(UInt32(hsemSemFlash), sem2TimeoutMs) != 0 else { return nil }
        smk_stm32wb_flash_wait_idle()
        flash.srRaw.write { $0.value = srClearMask }
        flashUnlock()
        if erase && cpu2 {
            _ = SHCI_C2_FLASH_EraseActivity(shciEraseActivityOn)
            if smk_wb_cpu2_unresponsive() != 0 {
                // Timed out with the flash unlocked and semaphore 2 held:
                // give both back and fail the run before any unit starts.
                flashLock()
                hsemRelease(hsemSemFlash)
                return nil
            }
        }
        return FlashGroup(erase: erase, cpu2: cpu2)
    }

    /// PRIMASK value to hand to unitEnd, or nil if the unit must not run.
    func unitStart() -> UInt32? {
        smkSettleDelay() // >= 5 us so CPU2 can take SEM7 between units
        let start = smk_now_ms()
        while true {
            let left = timeoutMs &- (smk_now_ms() &- start)
            guard left <= timeoutMs, smk_stm32wb_flash_wait_not_suspended(left) != 0 else { return nil }
            let primask = smk_irq_disable_save()
            if !(sem7Mode && cpu2) || smk_stm32wb_hsem_lock(UInt32(hsemSemCpu2Block), 0) != 0 {
                return primask
            }
            smk_irq_restore(primask)
            if smk_now_ms() &- start >= timeoutMs { return nil }
        }
    }

    func unitEnd(_ primask: UInt32) {
        if sem7Mode && cpu2 { hsemRelease(hsemSemCpu2Block) }
        smk_irq_restore(primask)
    }

    func end() {
        smk_stm32wb_flash_wait_idle()
        flash.cr.write { $0.value = 0 }
        flushCaches()
        if erase && cpu2 { _ = SHCI_C2_FLASH_EraseActivity(shciEraseActivityOff) }
        flashLock()
        hsemRelease(hsemSemFlash)
    }
}

struct STM32WBFlashBackend: FlashBackend {
    let base: Int
    let size: Int
    var eraseUnit: Int { page }
    var programUnit: Int { 8 }

    /// `[start, end)` must be page aligned, inside this port's reserved storage
    /// window and below any CPU2 secure-flash area; otherwise size is 0 (the
    /// backend is disabled and never touches flash).
    init(start: Int, end: Int) {
        // SFSA guard: only CPU2 sets the secure-flash start page; CPU1 may use
        // flash below it. FSD = 0 means a secure area exists.
        let sfr = flash.sfr.read().value
        let secureStart = flashBase + Int(sfr & 0xFF) << 12
        let secureArea = sfr & (1 << 8) == 0
        if start >= storageWindowStart, end > start, end <= storageWindowEnd,
           start % page == 0, end % page == 0, !(secureArea && secureStart <= end) {
            base = start
            size = end - start
        } else {
            base = 0
            size = 0
        }
    }

    /// The keymap store's page (`__smk_keymap_store_*`).
    static func keymapRegion() -> STM32WBFlashBackend {
        STM32WBFlashBackend(
            start: Int(bitPattern: withUnsafePointer(to: &smkKeymapStoreStartSymbol) { UnsafeRawPointer($0) }),
            end: Int(bitPattern: withUnsafePointer(to: &smkKeymapStoreEndSymbol) { UnsafeRawPointer($0) }))
    }

    /// The two bond banks (`__smk_bond_store_*`), for BtstackFlashBank.swift.
    static func bondRegion() -> STM32WBFlashBackend {
        STM32WBFlashBackend(
            start: Int(bitPattern: withUnsafePointer(to: &smkBondStoreStartSymbol) { UnsafeRawPointer($0) }),
            end: Int(bitPattern: withUnsafePointer(to: &smkBondStoreEndSymbol) { UnsafeRawPointer($0) }))
    }

    /// No erase journal on stm32wb: double words are write-once under ECC and
    /// the scrub already repairs torn writes.
    static func bondJournalRegion() -> STM32WBFlashBackend? { nil }

    /// Plain reads of the memory-mapped region. A torn double word raises the
    /// ECC NMI above; the handler records the address, and a hit inside this
    /// region erases that page and reads again (blank), so the store sees "no
    /// frame" and BTstack sees an empty bank instead of the board hanging.
    func withContents<R>(_ body: (Span<UInt8>) -> R) -> R {
        let bytes = UnsafeBufferPointer(start: UnsafePointer<UInt8>(bitPattern: base), count: size)
        smkEccHit = false
        var result = body(bytes.span)
        smk_isb() // compiler barrier: the reads above are done before the flag is read
        // One repair per page at most: each blanks one page, and a second torn
        // page may only show up on the re-read.
        var passes = size / page
        while passes > 0 && repairTornPage() {
            passes -= 1
            result = body(bytes.span)
            smk_isb()
        }
        smkEccHit = false
        return result
    }

    /// If the NMI saw an ECC error inside this region, erases that page and
    /// returns true (the caller reads again). Kept out of line: withContents
    /// is generic and specialised per caller, and this must not be repeated.
    @inline(never)
    private func repairTornPage() -> Bool {
        guard smkEccHit else { return false }
        smkEccHit = false
        guard size > 0, smkEccAddress >= base, smkEccAddress < base + size else { return false }
        let unit = (smkEccAddress - base) / page * page
        _ = erase(offset: unit, length: page)
        smkEccHit = false
        return true
    }

    func erase(offset: Int, length: Int) -> Bool {
        guard size > 0, offset >= 0, length > 0, offset + length <= size,
              offset % page == 0, length % page == 0 else { return false }
        guard let group = FlashGroup.begin(erase: true) else { return false }
        var ok = true
        var pageIndex = (base + offset - flashBase) / page
        let end = pageIndex + length / page
        while pageIndex < end && ok {
            if let primask = group.unitStart() {
                smk_stm32wb_flash_wait_idle()
                let pnb = UInt32(pageIndex) << crPnbShift
                flash.cr.write { $0.value = crPer | pnb }
                flash.cr.write { $0.value = crPer | pnb | crStrt }
                smk_stm32wb_flash_wait_idle()
                flash.cr.write { $0.value = 0 }
                group.unitEnd(primask)
                ok = flashErrorsClear()
            } else {
                ok = false
            }
            pageIndex += 1
        }
        group.end()
        return ok
    }

    func program(offset: Int, _ data: Span<UInt8>) -> Bool {
        guard size > 0, offset >= 0, data.count > 0, offset + data.count <= size,
              offset % 8 == 0, data.count % 8 == 0 else { return false }
        guard let group = FlashGroup.begin(erase: false) else { return false }
        var ok = true
        var i = 0
        let address = base + offset
        while i < data.count && ok {
            let lo = UInt32(data[i]) | (UInt32(data[i + 1]) << 8)
                | (UInt32(data[i + 2]) << 16) | (UInt32(data[i + 3]) << 24)
            let hi = UInt32(data[i + 4]) | (UInt32(data[i + 5]) << 8)
                | (UInt32(data[i + 6]) << 16) | (UInt32(data[i + 7]) << 24)
            if let primask = group.unitStart() {
                smk_stm32wb_flash_wait_idle()
                flash.cr.write { $0.value = crPg }
                // Two ordered 32-bit stores form the double word.
                Register<GPIOWord>(unsafeAddress: UInt(address + i)).write { $0.value = lo }
                smk_isb()
                Register<GPIOWord>(unsafeAddress: UInt(address + i + 4)).write { $0.value = hi }
                smk_stm32wb_flash_wait_idle()
                flash.cr.write { $0.value = 0 }
                group.unitEnd(primask)
                ok = flashErrorsClear()
            } else {
                ok = false
            }
            i += 8
        }
        group.end()
        return ok
    }
}

typealias PlatformFlashBackend = STM32WBFlashBackend

let platformKeymapStorage: any KeymapStorage = FlashKeymapStore(backend: STM32WBFlashBackend.keymapRegion())
