// Flash backend for the nRF52840 (both boards): the runtime keymap store (one
// 4 KB page) and, on nrf52840dk only, through ports/common/BtstackFlashBank.swift
// the two BLE bond banks. Regions are reserved in the linker scripts:
//   nrf52840dk        0xFD000 / 0xFE000  bond banks   __smk_bond_store_start/end
//                     0xFF000            keymap       __smk_keymap_store_start/end
//   feather_nrf52840  0xF3000            keymap (top page of the bootloader's
//                     DFU-preserved app-data area; no BLE, so no bonds)
// Design: docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md 4.4.4.
// The store logic is the shared, host-tested `FlashKeymapStore`; how a run is
// cut into short steps is the shared, host-tested `NvmcWorkPlan`.
//
// NVMC facts (nrf52840.h / nrf52840_bitfields.h, nrfx_nvmc.c): page erase unit
// 4 KB, program unit one 32-bit word; CONFIG.WEN Ren 0 / Wen 1 / Een 2; the
// 52840 has no separate partial-erase mode, so partial erase runs in Een mode:
// ERASEPAGEPARTIALCFG = pulse length in ms (7 bits), ERASEPAGEPARTIAL = page
// address, wait READY; the pulses on a page must sum to 85 ms.
//
// Two ways to run the steps, picked at runtime:
//  * direct (feather always; the dk when MPSL is not initialized): steps back
//    to back from the main loop, interrupts enabled, so SysTick and USB are
//    serviced between steps. Feather links MPSL's core (the SDC transport polls
//    mpsl_low_priority_process) but no mpsl_timeslot_* symbol.
//  * timeslot (the dk with MPSL running, FlashSync.swift): the radio is
//    scheduled by MPSL, and a stalled CPU would wreck a connection event, so
//    each step runs inside its own granted timeslot.
// Either way no step stalls the core for more than about 1 ms.

import Synchronization

// Linker symbols (storage_nrf52840dk.ld / feather_nrf52840.ld). Only their
// addresses are used.
@_extern(c, "__smk_keymap_store_start") nonisolated(unsafe) var smkKeymapStoreStartSymbol: UInt8
@_extern(c, "__smk_keymap_store_end") nonisolated(unsafe) var smkKeymapStoreEndSymbol: UInt8
#if !SMK_BOARD_FEATHER_NRF52840
@_extern(c, "__smk_bond_store_start") nonisolated(unsafe) var smkBondStoreStartSymbol: UInt8
@_extern(c, "__smk_bond_store_end") nonisolated(unsafe) var smkBondStoreEndSymbol: UInt8
@_extern(c, "__smk_bond_journal_start") nonisolated(unsafe) var smkBondJournalStartSymbol: UInt8
@_extern(c, "__smk_bond_journal_end") nonisolated(unsafe) var smkBondJournalEndSymbol: UInt8
#endif

// NVMC @ 0x4001E000. READY bit 0 (1 = ready).
@Register(bitWidth: 32)
struct NvmcReady {
    @ReadOnly(bits: 0..<1, as: Bool.self) var ready: READY
}

@RegisterBlock
struct NvmcBlock {
    @RegisterBlock(offset: 0x400) var ready: Register<NvmcReady>
    @RegisterBlock(offset: 0x504) var config: Register<GPIOWord>
    @RegisterBlock(offset: 0x518) var erasePagePartial: Register<GPIOWord>
    @RegisterBlock(offset: 0x51C) var erasePagePartialCfg: Register<GPIOWord>
}
private let nvmc = NvmcBlock(unsafeAddress: 0x4001_E000)

private let configRen: UInt32 = 0
private let configWen: UInt32 = 1
private let configEen: UInt32 = 2

private let flashPage: Int = 4096
// Where each board's linker scripts reserve storage. A symbol outside this
// window disables the backend instead of erasing an unexpected address.
#if SMK_BOARD_FEATHER_NRF52840
private let keymapWindowStart: Int = 0x000F_3000
private let keymapWindowEnd: Int = 0x000F_4000
#else
private let keymapWindowStart: Int = 0x000F_F000
private let keymapWindowEnd: Int = 0x0010_0000
private let bondWindowStart: Int = 0x000F_D000
private let bondJournalWindowStart: Int = 0x000F_C000
private let bondWindowEnd: Int = 0x000F_F000
#endif

// The one busy-wait on this peripheral. Its own symbol so
// tools/build_all.sh --check-polls can confirm the loop survives. Hardware
// bounded (<= ~1 ms), no timeout.
@c
@inline(never)
func smk_nrf_nvmc_wait_ready() {
    while !nvmc.ready.read().ready {}
}

/// Runs one step of `plan`. Used by both paths; in the timeslot path this is
/// called at interrupt level inside a granted slot. `dst` is the absolute
/// flash address of word 0 of a program run, `src` the address of its bytes
/// (little-endian words, any alignment). Erase steps carry their own absolute
/// page address.
func nvmcExecute(_ step: NvmcStep, dst: Int, src: Int) {
    switch step {
    case let .erasePulse(pageOffset):
        nvmc.erasePagePartialCfg.write { $0.value = UInt32(smkNvmcPartialEraseStepMs) }
        nvmc.config.write { $0.value = configEen }
        nvmc.erasePagePartial.write { $0.value = UInt32(truncatingIfNeeded: pageOffset) }
        smk_nrf_nvmc_wait_ready()
        nvmc.config.write { $0.value = configRen }
    case let .writeWords(firstWord, count):
        let bytes = UnsafePointer<UInt8>(bitPattern: src)!
        nvmc.config.write { $0.value = configWen }
        var w = firstWord
        let end = firstWord + count
        while w < end {
            let p = w * 4
            let word = UInt32(bytes[p]) | (UInt32(bytes[p + 1]) << 8)
                | (UInt32(bytes[p + 2]) << 16) | (UInt32(bytes[p + 3]) << 24)
            smk_nrf_nvmc_wait_ready()
            Register<GPIOWord>(unsafeAddress: UInt(dst + p)).write { $0.value = word }
            atomicMemoryFence(ordering: .sequentiallyConsistent) // DMB, as nrfx_nvmc.c
            w += 1
        }
        smk_nrf_nvmc_wait_ready()
        nvmc.config.write { $0.value = configRen }
    }
}

/// Runs a whole plan with timeslots if MPSL is running, else directly.
private func nrfRun(_ plan: NvmcWorkPlan, dst: Int, src: Int) -> Bool {
    #if !SMK_BOARD_FEATHER_NRF52840
    if let ok = nrfFlashSyncRun(plan, dst: dst, src: src) { return ok }
    #endif
    var i = 0
    while let step = plan.step(at: i) {
        nvmcExecute(step, dst: dst, src: src)
        i += 1
    }
    return true
}

struct NrfFlashBackend: FlashBackend {
    let base: Int
    let size: Int
    var eraseUnit: Int { flashPage }
    var programUnit: Int { 4 }
    // A torn partial erase can leave cells that read 0xFF but are not erased
    // until the pulses have summed to 85 ms, so never trust a blank read.
    var eraseEvenIfBlank: Bool { true }

    init(start: Int, end: Int, windowStart: Int, windowEnd: Int) {
        if start >= windowStart, end > start, end <= windowEnd,
           start % flashPage == 0, end % flashPage == 0 {
            base = start
            size = end - start
        } else {
            base = 0
            size = 0
        }
    }

    static func keymapRegion() -> NrfFlashBackend {
        NrfFlashBackend(
            start: Int(bitPattern: withUnsafePointer(to: &smkKeymapStoreStartSymbol) { UnsafeRawPointer($0) }),
            end: Int(bitPattern: withUnsafePointer(to: &smkKeymapStoreEndSymbol) { UnsafeRawPointer($0) }),
            windowStart: keymapWindowStart, windowEnd: keymapWindowEnd)
    }

    func withContents<R>(_ body: (Span<UInt8>) -> R) -> R {
        let bytes = UnsafeBufferPointer(start: UnsafePointer<UInt8>(bitPattern: base), count: size)
        return body(bytes.span)
    }

    func erase(offset: Int, length: Int) -> Bool {
        guard size > 0, offset >= 0, length > 0, offset + length <= size,
              offset % flashPage == 0, length % flashPage == 0 else { return false }
        let plan = NvmcWorkPlan.erase(firstOffset: base + offset, pageCount: length / flashPage, pageSize: flashPage)
        return nrfRun(plan, dst: 0, src: 0)
    }

    func program(offset: Int, _ data: Span<UInt8>) -> Bool {
        guard size > 0, offset >= 0, data.count > 0, offset + data.count <= size,
              offset % 4 == 0, data.count % 4 == 0 else { return false }
        let plan = NvmcWorkPlan.program(wordCount: data.count / 4)
        return data.withUnsafeBufferPointer { buf in
            nrfRun(plan, dst: base + offset, src: Int(bitPattern: buf.baseAddress))
        }
    }
}

#if !SMK_BOARD_FEATHER_NRF52840
// ports/common/BtstackFlashBank.swift's two coupling points.
typealias PlatformFlashBackend = NrfFlashBackend

extension NrfFlashBackend {
    static func bondRegion() -> NrfFlashBackend {
        NrfFlashBackend(
            start: Int(bitPattern: withUnsafePointer(to: &smkBondStoreStartSymbol) { UnsafeRawPointer($0) }),
            end: Int(bitPattern: withUnsafePointer(to: &smkBondStoreEndSymbol) { UnsafeRawPointer($0) }),
            windowStart: bondWindowStart, windowEnd: bondWindowEnd)
    }

    /// The one-page bond-bank erase journal (`__smk_bond_journal_*`, 0xFC000).
    static func bondJournalRegion() -> NrfFlashBackend? {
        NrfFlashBackend(
            start: Int(bitPattern: withUnsafePointer(to: &smkBondJournalStartSymbol) { UnsafeRawPointer($0) }),
            end: Int(bitPattern: withUnsafePointer(to: &smkBondJournalEndSymbol) { UnsafeRawPointer($0) }),
            windowStart: bondJournalWindowStart, windowEnd: bondWindowStart)
    }
}
#endif

let platformKeymapStorage: any KeymapStorage = FlashKeymapStore(backend: NrfFlashBackend.keymapRegion())
