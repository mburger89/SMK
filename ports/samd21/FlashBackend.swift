// Runtime keymap store backend for SAMD21 (Seeed XIAO M0): the last 4 KB of
// the 256 KB flash (16 rows of 256 B), reserved in the linker script as
// `__smk_keymap_store_start/end`. The store logic itself is the shared,
// host-tested `FlashKeymapStore` (Sources/SMKCore/FlashKeymapStore.swift);
// this file only knows how to erase a row and program a page.
// Design: docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md 4.4.1.
//
// NVMCTRL command sequences (register facts from the vendored ASF headers,
// sequence cross-checked against ASF's hpl_nvmctrl.c):
//   erase row   READY, clear STATUS, ADDR = byte address / 2, CTRLA = ER | key
//   write page  READY, PBC, READY, clear STATUS, fill the page buffer with
//               32-bit stores to the page's own address, READY, ADDR, WP
// CTRLB.MANW = 1 so the buffer is committed only by WP. All register access
// is swift-mmio, including the page-buffer stores: they are volatile and
// must stay ordered against the CTRLA writes. While a command runs the CPU
// stalls on its own flash fetches; no interrupts are masked.

// Linker symbols (samd21g18a_xiao_flash.ld). Only their addresses are used.
@_extern(c, "__smk_keymap_store_start") nonisolated(unsafe) var smkKeymapStoreStartSymbol: UInt8
@_extern(c, "__smk_keymap_store_end") nonisolated(unsafe) var smkKeymapStoreEndSymbol: UInt8

private let nvmCmdErase: UInt32 = 0x02
private let nvmCmdWritePage: UInt32 = 0x04
private let nvmCmdUnlockRegion: UInt32 = 0x41
private let nvmCmdPageBufferClear: UInt32 = 0x44
private let nvmCmdInvalidateAll: UInt32 = 0x46
private let nvmCmdKey: UInt32 = 0xA5 << 8
private let nvmCtrlbManw: UInt32 = 1 << 7
// STATUS: PROGE 2, LOCKE 3, NVME 4 are the error bits; the full mask also
// holds LOAD (bit 1), SB (bit 8) and the others, write-1-to-clear.
private let nvmStatusClearMask: UInt16 = 0x011F
private let nvmStatusErrorMask: UInt16 = 0x001C

private let nvmFlashEnd: Int = 0x4_0000
private let nvmRowSize: Int = 256
private let nvmPageSize: Int = 64
private let nvmRegionSize: Int = 0x4000 // LOCK covers 16 regions of 16 KB

// The one busy-wait on this peripheral. Its own symbol so
// tools/build_all.sh --check-polls can confirm the loop survives.
@c
@inline(never)
func smk_samd21_nvm_wait_ready() {
    while !nvmctrl.intflag.read().ready {}
}

private func nvmCommand(_ cmd: UInt32) {
    nvmctrl.ctrla.write { $0.value = UInt16(truncatingIfNeeded: cmd | nvmCmdKey) }
}

struct SAMD21FlashBackend: FlashBackend {
    let base: Int
    let size: Int
    var eraseUnit: Int { nvmRowSize }
    var programUnit: Int { nvmPageSize }

    init() {
        let start = Int(bitPattern: withUnsafePointer(to: &smkKeymapStoreStartSymbol) { UnsafeRawPointer($0) })
        let end = Int(bitPattern: withUnsafePointer(to: &smkKeymapStoreEndSymbol) { UnsafeRawPointer($0) })
        // Refuse (size 0 = store disabled) anything not row-aligned or not
        // inside the chip's flash, rather than ever erasing a stray address.
        if start >= 0x2000, end > start, end <= nvmFlashEnd,
           start % nvmRowSize == 0, end % nvmRowSize == 0 {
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

    // Starts every erase/program group: manual write mode, region unlocked.
    private func prepare(address: Int) {
        nvmctrl.ctrlb.modify { $0.value |= nvmCtrlbManw }
        let regionBit = UInt16(1) << UInt16(address / nvmRegionSize)
        if nvmctrl.lock.read().value & regionBit == 0 { // 0 = locked
            smk_samd21_nvm_wait_ready()
            nvmctrl.addr.write { $0.value = UInt32(address / 2) }
            nvmCommand(nvmCmdUnlockRegion)
            smk_samd21_nvm_wait_ready()
        }
    }

    private func finish() {
        smk_samd21_nvm_wait_ready()
        nvmCommand(nvmCmdInvalidateAll)
        smk_samd21_nvm_wait_ready()
    }

    private func clearStatus() {
        nvmctrl.status.write { $0.value = nvmStatusClearMask }
    }

    private func statusOk() -> Bool {
        nvmctrl.status.read().value & nvmStatusErrorMask == 0
    }

    func erase(offset: Int, length: Int) -> Bool {
        guard size > 0, offset >= 0, length > 0, offset + length <= size,
              offset % nvmRowSize == 0, length % nvmRowSize == 0 else { return false }
        prepare(address: base + offset)
        var ok = true
        var row = base + offset
        let end = row + length
        while row < end && ok {
            smk_samd21_nvm_wait_ready()
            clearStatus()
            nvmctrl.addr.write { $0.value = UInt32(row / 2) }
            nvmCommand(nvmCmdErase)
            smk_samd21_nvm_wait_ready()
            ok = statusOk()
            row += nvmRowSize
        }
        finish()
        return ok
    }

    func program(offset: Int, _ data: Span<UInt8>) -> Bool {
        guard size > 0, offset >= 0, data.count > 0, offset + data.count <= size,
              offset % nvmPageSize == 0, data.count % nvmPageSize == 0 else { return false }
        prepare(address: base + offset)
        var ok = true
        var done = 0
        while done < data.count && ok {
            let page = base + offset + done
            smk_samd21_nvm_wait_ready()
            nvmCommand(nvmCmdPageBufferClear)
            smk_samd21_nvm_wait_ready()
            clearStatus()
            var w = 0
            while w < nvmPageSize {
                let i = done + w
                let word = UInt32(data[i]) | (UInt32(data[i + 1]) << 8)
                    | (UInt32(data[i + 2]) << 16) | (UInt32(data[i + 3]) << 24)
                Register<GPIOWord>(unsafeAddress: UInt(page + w)).write { $0.value = word }
                w += 4
            }
            smk_samd21_nvm_wait_ready()
            nvmctrl.addr.write { $0.value = UInt32(page / 2) }
            nvmCommand(nvmCmdWritePage)
            smk_samd21_nvm_wait_ready()
            ok = statusOk()
            done += nvmPageSize
        }
        finish()
        return ok
    }
}

let platformKeymapStorage: any KeymapStorage = FlashKeymapStore(backend: SAMD21FlashBackend())
