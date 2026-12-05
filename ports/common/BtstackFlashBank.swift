// BLE bond persistence glue: a `hal_flash_bank_t` over two equal flash banks,
// handed to BTstack's own `btstack_tlv_flash_bank.c` (with `le_device_db_tlv.c`)
// through ports/common/smk_btstack_tlv.c. Listed only for the BLE ports that
// persist bonds (stm32wb, nrf52840dk). Design:
// docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md 4.5.
//
// What a port provides (the only coupling):
//   typealias PlatformFlashBackend: FlashBackend      (its FlashBackend.swift)
//   PlatformFlashBackend.bondRegion() -> PlatformFlashBackend
//       the two-bank bond region, built from `__smk_bond_store_start/end`;
//       a disabled backend (size 0) makes bonds fall back to btstack_tlv_none.
//   PlatformFlashBackend.bondJournalRegion() -> PlatformFlashBackend?
//       an optional one-page erase journal (nrf52840dk only); nil = none.
// The bank math and its bounds/alignment checks are the shared, host-tested
// `FlashBankPair` (Sources/SMKCore/FlashKeymapStore.swift).

// hal_flash_bank.h's `hal_flash_bank_t`: five function pointers in
// declaration order (get_size, get_alignment, erase, read, write) — the same
// verified-mirror class as BtstackUartVtable / BtstackPacketCallbackRegistration.
struct HalFlashBankVtable {
    var getSize: (@convention(c) (UnsafeMutableRawPointer?) -> UInt32)?
    var getAlignment: (@convention(c) (UnsafeMutableRawPointer?) -> UInt32)?
    var erase: (@convention(c) (UnsafeMutableRawPointer?, Int32) -> Void)?
    var read: (@convention(c) (UnsafeMutableRawPointer?, Int32, UInt32, UnsafeMutablePointer<UInt8>?, UInt32) -> Void)?
    var write: (@convention(c) (UnsafeMutableRawPointer?, Int32, UInt32, UnsafePointer<UInt8>?, UInt32) -> Void)?
}

nonisolated(unsafe) private var bondPair: FlashBankPair<PlatformFlashBackend>? = nil

private func bankGetSize(_ context: UnsafeMutableRawPointer?) -> UInt32 {
    bondPair?.bankSize ?? 0
}

private func bankGetAlignment(_ context: UnsafeMutableRawPointer?) -> UInt32 {
    bondPair?.alignment ?? 1
}

private func bankErase(_ context: UnsafeMutableRawPointer?, _ bank: Int32) {
    bondPair?.erase(bank: Int(bank))
}

private func bankRead(_ context: UnsafeMutableRawPointer?, _ bank: Int32, _ offset: UInt32,
                      _ buffer: UnsafeMutablePointer<UInt8>?, _ size: UInt32) {
    guard let buffer else { return }
    bondPair?.read(bank: Int(bank), offset: Int(offset),
                   into: UnsafeMutableRawBufferPointer(start: buffer, count: Int(size)))
}

private func bankWrite(_ context: UnsafeMutableRawPointer?, _ bank: Int32, _ offset: UInt32,
                       _ data: UnsafePointer<UInt8>?, _ size: UInt32) {
    guard let data else { return }
    bondPair?.write(bank: Int(bank), offset: Int(offset),
                    UnsafeBufferPointer(start: data, count: Int(size)).span)
}

// Static storage: BTstack keeps the pointer for the life of the program.
nonisolated(unsafe) private var smkFlashBankVtable = HalFlashBankVtable(
    getSize: bankGetSize,
    getAlignment: bankGetAlignment,
    erase: bankErase,
    read: bankRead,
    write: bankWrite
)

@_extern(c, "smk_btstack_tlv_setup")
func smk_btstack_tlv_setup(_ bankImpl: UnsafeRawPointer, _ bankContext: UnsafeMutableRawPointer?)

@_extern(c, "smk_btstack_tlv_setup_none")
func smk_btstack_tlv_setup_none()

@_extern(c, "smk_btstack_tlv_current_bank")
func smk_btstack_tlv_current_bank() -> Int32

/// Keeps `scrub()`'s digest observable (an exported function reads it), so the
/// compiler cannot drop the region reads, which have no other side effect.
nonisolated(unsafe) private var bondScrubDigest: UInt8 = 0

@c
func smk_bond_scrub_digest() -> UInt8 { bondScrubDigest }

/// Called from smk_btstack_tlv.c right after BTstack's TLV init with the bank
/// BTstack is NOT using. Erases it unless blank, at boot, where no connection
/// can make CPU2 refuse the erase. A later migration then finds its target
/// blank and skips the runtime erase.
@c
func smk_bond_erase_spare_bank(_ bank: Int32) {
    // Journal recovery needs BTstack's chosen bank (the spare's other half),
    // so it runs here, after TLV init, before the spare is erased.
    if bank == 0 || bank == 1 { bondPair?.recoverInterruptedErase(currentBank: 1 - Int(bank)) }
    if bondPair?.eraseIfNotBlank(bank: Int(bank)) == true, bank == 0 || bank == 1 {
        spareMaintainer.noteCleaned(current: 1 - Int(bank))
    }
}

nonisolated(unsafe) private var spareMaintainer = SpareBankMaintainer()

/// Idle-time spare erase, called once per `smk_platform_poll()`. After a
/// migration the old bank is the dirty spare; BTstack's next migration skips
/// its own erase only if the target reads blank, and a runtime erase during a
/// connection may be refused (stm32wb: CPU2) or leave it half done (nRF). So
/// blank the spare from the main loop, outside any BTstack callback, only
/// while no BLE link exists. One-off stall per migration: about 25 ms on
/// stm32wb, about 0.25 s of MPSL timeslots on the dk. A failure retries after 10 s.
@c
func smk_bond_maintain() {
    guard let pair = bondPair else { return }
    let current = Int(smk_btstack_tlv_current_bank())
    let now = smk_now_ms()
    guard let spare = spareMaintainer.nextErase(currentBank: current, connected: smkBleLinkUp(), nowMs: now) else { return }
    let ok = pair.eraseIfNotBlank(bank: spare)
    spareMaintainer.finished(currentBank: current, ok: ok, nowMs: smk_now_ms())
}

/// Installs the global BTstack TLV. Call after `btstack_run_loop_init` and
/// before `hci_init`/`sm_init`.
@c
func smk_bond_storage_init() {
    bondPair = FlashBankPair(backend: PlatformFlashBackend.bondRegion(),
                             journal: PlatformFlashBackend.bondJournalRegion())
    if let pair = bondPair {
        // Read the whole region once BEFORE BTstack picks a bank: a backend
        // that repairs ECC-torn pages on read (stm32wb) must do so now, since
        // erasing the page of an already chosen bank would leave it headerless.
        bondScrubDigest = pair.scrub()
        withUnsafePointer(to: &smkFlashBankVtable) { smk_btstack_tlv_setup(UnsafeRawPointer($0), nil) }
    } else {
        smk_btstack_tlv_setup_none()
    }
}
