// Flash backend for the RP2040 family (RP2040 and RP2350): one 4 KB sector
// behind the shared FlashKeymapStore (Sources/SMKCore/FlashKeymapStore.swift),
// replacing this port's former hand-written frame/erase/program store. The
// frame format is unchanged (the same 11-byte KeymapFrame header at the start
// of the sector), so a frame written by the old store still loads.
//
// Erase/program go through pico-sdk's flash_range_erase/flash_range_program
// (real extern symbols, hardware/flash.h), each inside an interrupts-off
// window because XIP is unavailable while the flash is written. Both
// functions end with rom_flash_flush_cache() (hardware_flash/flash.c, the one
// source for RP2040 and RP2350), which invalidates the XIP cache, so the
// store's read-back through the XIP window sees the real flash contents.
//
// The BLE bond banks (pico_btstack_flash_bank, via flash_safe_execute) use
// the same IRQs-off discipline on these single-core builds and live in
// different sectors (platform/smk_flash_layout.h); both run from the main
// loop and never nest.
//
// save_and_disable_interrupts()/restore_interrupts() are `__force_inline
// static`, so they are wrapped in platform/flash_irq_wrappers.c, which also
// supplies the keymap sector's offset (PICO_FLASH_SIZE_BYTES and the
// RP2350-E10 spare sector are macros Swift cannot see). `size_t count` is
// Swift `Int`, this project's size_t convention.

@_extern(c, "flash_range_erase")
func flash_range_erase(_ flashOffset: UInt32, _ count: Int)

@_extern(c, "flash_range_program")
func flash_range_program(_ flashOffset: UInt32, _ data: UnsafePointer<UInt8>, _ count: Int)

@_extern(c, "smk_save_and_disable_interrupts")
func smk_save_and_disable_interrupts() -> UInt32

@_extern(c, "smk_restore_interrupts")
func smk_restore_interrupts(_ savedIrq: UInt32)

@_extern(c, "smk_keymap_store_offset")
func smk_keymap_store_offset() -> UInt32

// XIP_BASE is 0x10000000 on both chips (rp2040 and rp2350 addressmap.h).
// Flash is memory-mapped for reads at XIP_BASE at all times.
private let xipBase: UInt = 0x1000_0000

// FLASH_SECTOR_SIZE / FLASH_PAGE_SIZE (hardware/flash.h), the same on both chips.
private let flashSectorSize: Int = 4096
private let flashPageSize: Int = 256

// Interrupts-disabled window around flash erase/program. Non-copyable so the
// saved IRQ state is restored exactly once, by deinit when `end()` consumes it.
// (An explicit `discard self` is rejected by Embedded Swift 6.4.2 outside
// @export(interface)/@frozen types.)
struct FlashWriteCriticalSection: ~Copyable {
    private let saved: UInt32

    init() { saved = smk_save_and_disable_interrupts() }

    consuming func end() {}

    deinit { smk_restore_interrupts(saved) }
}

struct RP2040FlashBackend: FlashBackend {
    var size: Int { flashSectorSize }
    var eraseUnit: Int { flashSectorSize }
    var programUnit: Int { flashPageSize }

    // Computed, not stored: the offset comes from a C call, which stays out
    // of the global initializer below.
    private var flashOffset: UInt32 { smk_keymap_store_offset() }

    // Plain memory reads through the XIP window, deliberately not swift-mmio:
    // this is flash contents, not a peripheral register.
    func withContents<R>(_ body: (Span<UInt8>) -> R) -> R {
        let bytes = UnsafeBufferPointer(
            start: UnsafePointer<UInt8>(bitPattern: xipBase + UInt(flashOffset)), count: size)
        return body(bytes.span)
    }

    func erase(offset: Int, length: Int) -> Bool {
        guard offset >= 0, length > 0, offset + length <= size,
              offset % flashSectorSize == 0, length % flashSectorSize == 0 else { return false }
        let cs = FlashWriteCriticalSection()
        flash_range_erase(flashOffset + UInt32(offset), length)
        cs.end()
        return true
    }

    func program(offset: Int, _ data: Span<UInt8>) -> Bool {
        guard offset >= 0, data.count > 0, offset + data.count <= size,
              offset % flashPageSize == 0, data.count % flashPageSize == 0 else { return false }
        let target = flashOffset + UInt32(offset)
        let cs = FlashWriteCriticalSection()
        data.withUnsafeBufferPointer { flash_range_program(target, $0.baseAddress!, $0.count) }
        cs.end()
        return true
    }
}

let platformKeymapStorage: any KeymapStorage = FlashKeymapStore(backend: RP2040FlashBackend())
