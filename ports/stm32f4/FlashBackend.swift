// Runtime keymap store backend for STM32F4 (STM32F411, WeAct Black Pill):
// sector 1 (16 KB at 0x08004000, the smallest erase unit on this chip),
// reserved in the linker script as `__smk_keymap_store_start/end`; the
// vector table stays alone in sector 0 and code starts at 0x08008000. The
// frame uses the first 4 KB of the sector. The store logic itself is the
// shared, host-tested `FlashKeymapStore` (Sources/SMKCore/FlashKeymapStore.swift).
// Design: docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md 4.4.2.
//
// Sequences (the register recipe BTstack's vendored ST HAL documents):
//   erase  wait BSY, clear SR errors, unlock (KEY1, KEY2), CR = PSIZE x32 |
//          SER | SNB, then STRT, wait BSY, check SR, clear SER/SNB, flush the
//          data cache, lock
//   write  unlock, CR = PSIZE x32 | PG, per 32-bit word a volatile store and
//          a BSY wait, check SR, clear PG, flush the data cache, lock
// No interrupts are masked: the core stalls on its own flash fetches for the
// whole erase (hundreds of ms), so USB and SysTick wait; the SysTick clock
// loses about that much time (see CLAUDE.md, SysTick paragraph).

// Linker symbols (STM32F411CEUx_FLASH.ld). Only their addresses are used.
@_extern(c, "__smk_keymap_store_start") nonisolated(unsafe) var smkKeymapStoreStartSymbol: UInt8
@_extern(c, "__smk_keymap_store_end") nonisolated(unsafe) var smkKeymapStoreEndSymbol: UInt8

private let flashKey1: UInt32 = 0x4567_0123
private let flashKey2: UInt32 = 0xCDEF_89AB
private let crPg: UInt32 = 1 << 0
private let crSer: UInt32 = 1 << 1
private let crSnbShift: UInt32 = 3
private let crPsizeWord: UInt32 = 0b10 << 8 // x32, 2.7-3.6 V
private let crStrt: UInt32 = 1 << 16
private let crLock: UInt32 = 1 << 31
// SR error flags: EOP 0, OPERR 1, WRPERR 4, PGAERR 5, PGPERR 6, PGSERR 7,
// RDERR 8 (write 1 to clear). EOP is only cleared, never an error.
private let srClearMask: UInt32 = 0x0000_01F3
private let srErrorMask: UInt32 = 0x0000_01F2

private let flashBase: Int = 0x0800_0000
private let sector16K: Int = 0x4000

// The one busy-wait on this peripheral. Its own symbol so
// tools/build_all.sh --check-polls can confirm the loop survives.
@c
@inline(never)
func smk_stm32f4_flash_wait_idle() {
    while flash.sr.read().bsy {}
}

private func flashUnlock() {
    if flash.cr.read().value & crLock != 0 {
        flash.keyr.write { $0.value = flashKey1 }
        flash.keyr.write { $0.value = flashKey2 }
    }
}

private func flashLock() {
    flash.cr.modify { $0.value |= crLock }
}

// DCRST may only be written while the data cache is off (RM0383).
private func flushDataCache() {
    flash.acr.modify { $0.dcen = false }
    flash.acr.modify { $0.dcrst = true }
    flash.acr.modify { $0.dcrst = false }
    flash.acr.modify { $0.dcen = true }
}

private func flashErrorsClear() -> Bool {
    flash.srRaw.read().value & srErrorMask == 0
}

struct STM32F4FlashBackend: FlashBackend {
    let base: Int
    let size: Int
    var eraseUnit: Int { sector16K }
    var programUnit: Int { 4 }

    init() {
        let start = Int(bitPattern: withUnsafePointer(to: &smkKeymapStoreStartSymbol) { UnsafeRawPointer($0) })
        let end = Int(bitPattern: withUnsafePointer(to: &smkKeymapStoreEndSymbol) { UnsafeRawPointer($0) })
        // Sectors 1-3 are the 16 KB ones after the vector sector; refuse
        // (size 0 = store disabled) anything else rather than ever erasing
        // a stray address or the vector table.
        if start >= flashBase + sector16K, end > start, end <= flashBase + 4 * sector16K,
           start % sector16K == 0, end % sector16K == 0 {
            base = start
            size = end - start
        } else {
            base = 0
            size = 0
        }
    }

    func withContents<R>(_ body: (Span<UInt8>) -> R) -> R {
        let bytes = UnsafeBufferPointer(start: UnsafePointer<UInt8>(bitPattern: base), count: size)
        return body(bytes.span)
    }

    func erase(offset: Int, length: Int) -> Bool {
        guard size > 0, offset >= 0, length > 0, offset + length <= size,
              offset % sector16K == 0, length % sector16K == 0 else { return false }
        var ok = true
        var sector = (base + offset - flashBase) / sector16K // sectors 0-3 are 16 KB each
        let end = sector + length / sector16K
        smk_stm32f4_flash_wait_idle()
        flash.srRaw.write { $0.value = srClearMask }
        flashUnlock()
        while sector < end && ok {
            let snb = UInt32(sector) << crSnbShift
            flash.cr.write { $0.value = crPsizeWord | crSer | snb }
            flash.cr.write { $0.value = crPsizeWord | crSer | snb | crStrt }
            smk_stm32f4_flash_wait_idle()
            ok = flashErrorsClear()
            flash.cr.write { $0.value = crPsizeWord }
            sector += 1
        }
        flushDataCache()
        flashLock()
        return ok
    }

    func program(offset: Int, _ data: Span<UInt8>) -> Bool {
        guard size > 0, offset >= 0, data.count > 0, offset + data.count <= size,
              offset % 4 == 0, data.count % 4 == 0 else { return false }
        var ok = true
        var i = 0
        let address = base + offset
        smk_stm32f4_flash_wait_idle()
        flash.srRaw.write { $0.value = srClearMask }
        flashUnlock()
        flash.cr.write { $0.value = crPsizeWord | crPg }
        while i < data.count && ok {
            let word = UInt32(data[i]) | (UInt32(data[i + 1]) << 8)
                | (UInt32(data[i + 2]) << 16) | (UInt32(data[i + 3]) << 24)
            Register<GPIOWord>(unsafeAddress: UInt(address + i)).write { $0.value = word }
            smk_stm32f4_flash_wait_idle()
            ok = flashErrorsClear()
            i += 4
        }
        flash.cr.write { $0.value = crPsizeWord }
        // Stale cached lines of the region would make the verify read lie.
        flushDataCache()
        flashLock()
        return ok
    }
}

let platformKeymapStorage: any KeymapStorage = FlashKeymapStore(backend: STM32F4FlashBackend())
