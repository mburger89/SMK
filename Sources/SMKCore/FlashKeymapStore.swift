// Flash-backed runtime keymap store, written once over a tiny per-port
// backend. Pure logic, no hardware calls: host-tested against a NOR-flash
// fake (Tests/SMKCoreTests/NorFlashFake.swift). Design:
// docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md
//
// Listed only in the ports that use it (samd21, stm32f4, stm32wb,
// nrf52840, rp2040) — the second exception to the "six lists" rule, same as
// IdlePolicy.swift: esp32c6 has its own NVS store and would only carry
// dead code.

/// One contiguous flash region owned by a store. Conformers are tiny
/// per-port value types; test fakes are classes.
protocol FlashBackend {
    /// Bytes in the region, a multiple of `eraseUnit`.
    var size: Int { get }
    /// Smallest erasable unit: nRF/WB page 4096, F4 sector 16384, SAMD21 row 256.
    var eraseUnit: Int { get }
    /// Smallest programmable unit: nRF/F4 4, WB 8, SAMD21 64 (one page buffer).
    var programUnit: Int { get }
    /// Memory-mapped view of the region's current contents (plain data
    /// reads, not MMIO).
    func withContents<R>(_ body: (Span<UInt8>) -> R) -> R
    /// Erases [offset, offset+length), both `eraseUnit`-aligned. On false
    /// the contents are unspecified.
    func erase(offset: Int, length: Int) -> Bool
    /// Programs `data` at `offset`; both are `programUnit` multiples. Each
    /// unit must be erased, or (bond banks only) be rewritten with
    /// all-zero bytes. false = not (fully) written.
    func program(offset: Int, _ data: Span<UInt8>) -> Bool
    /// True when a unit that reads blank may still be under-erased, so the
    /// store must erase every unit it is about to program instead of skipping
    /// blank ones. nRF52840: a torn partial erase leaves cells that read 0xFF
    /// but only count as erased once the pulses have added up to 85 ms.
    /// Default false.
    var eraseEvenIfBlank: Bool { get }
}

extension FlashBackend {
    var eraseEvenIfBlank: Bool { false }
}

private func roundUp(_ value: Int, to unit: Int) -> Int {
    (value + unit - 1) / unit * unit
}

/// True when every byte of `span[from..<to]` is 0xFF.
private func isBlank(_ span: Span<UInt8>, from: Int, to: Int) -> Bool {
    var i = from
    while i < to {
        if span[i] != 0xFF { return false }
        i += 1
    }
    return true
}

private func geometryIsUsable<B: FlashBackend>(_ backend: B) -> Bool {
    let eu = backend.eraseUnit
    let pu = backend.programUnit
    guard eu > 0, pu > 0, eu % pu == 0, backend.size > 0, backend.size % eu == 0 else { return false }
    return backend.size >= roundUp(smkKeymapFrameLen, to: eu)
}

final class FlashKeymapStore<Backend: FlashBackend>: KeymapStorage {
    private let backend: Backend
    private let enabled: Bool
    private var stage: [UInt8]?
    private var stageTotalLen: Int = 0

    init(backend: Backend) {
        self.backend = backend
        self.enabled = geometryIsUsable(backend)
        self.stage = nil
    }

    func load(into buf: inout MutableSpan<UInt8>) -> Int? {
        guard enabled else { return nil }
        return backend.withContents { contents in
            let frame = contents.extracting(0..<smkKeymapFrameLen)
            guard let payloadLen = smkKeymapFrameValidate(frame) else { return nil }
            guard payloadLen + 1 <= buf.count else { return nil }
            for i in 0..<payloadLen { buf[i] = frame[11 + i] }
            return payloadLen
        }
    }

    func erase() {
        // An abandoned upload must not keep its 4 KB stage alive.
        stage = nil
        guard enabled else { return }
        _ = eraseNonBlank(upTo: smkKeymapFrameLen)
    }

    func beginWrite(totalLength: UInt16) -> Int32 {
        // A new BEGIN always ends the previous upload, even if it is refused,
        // and frees its stage before the new one is allocated (lower peak heap).
        stage = nil
        guard enabled, Int(totalLength) <= smkKeymapMaxLen else { return -1 }
        stageTotalLen = Int(totalLength)
        stage = [UInt8](repeating: 0xFF, count: smkKeymapFrameLen)
        return 0
    }

    func writeChunk(offset: UInt16, _ data: Span<UInt8>) -> Int32 {
        guard stage != nil, Int(offset) + data.count <= stageTotalLen else { return -1 }
        for i in 0..<data.count { stage![11 + Int(offset) + i] = data[i] }
        return 0
    }

    func commit(crc32: UInt32) -> Int32 {
        guard enabled, var frame = stage else { return -1 }
        // The stage is single use: gone after COMMIT, success or failure.
        stage = nil
        let len = stageTotalLen
        guard smkCrc32(frame.span.extracting(11..<11 + len)) == crc32 else { return -1 }

        var header = frame.mutableSpan
        smkKeymapFrameWriteHeader(&header, payloadLen: len, crc32: crc32)

        let pu = backend.programUnit
        let used = roundUp(11 + len, to: pu)

        // Step 3. If the very first erase fails, nothing was modified as
        // far as we know (a backend may time out before touching a unit),
        // so the old frame is left alone. Any frame a half-done erase did
        // damage fails its CRC on the next boot anyway.
        switch eraseNonBlank(upTo: used) {
        case .ok: break
        case .failedFirst: return -1
        case .failed: return failCommit(used)
        }

        // Steps 4 and 5: everything but the unit holding the magic, then
        // that unit last, so a half-programmed frame never validates.
        if used > pu {
            if !backend.program(offset: pu, frame.span.extracting(pu..<used)) { return failCommit(used) }
        }
        if !backend.program(offset: 0, frame.span.extracting(0..<pu)) { return failCommit(used) }

        // Step 6: read back through the memory map and compare.
        let verified = backend.withContents { contents -> Bool in
            for i in 0..<used where contents[i] != frame[i] { return false }
            return true
        }
        return verified ? 0 : failCommit(used)
    }

    /// Step 7: best-effort cleanup, leaving "nothing stored".
    private func failCommit(_ used: Int) -> Int32 {
        _ = eraseNonBlank(upTo: used)
        return -1
    }

    private enum EraseResult { case ok, failedFirst, failed }

    /// Erases the erase units intersecting [0, upTo) that are not already
    /// all 0xFF (all of them when the backend's blank cells cannot be
    /// trusted, `eraseEvenIfBlank`), coalesced into runs.
    private func eraseNonBlank(upTo: Int) -> EraseResult {
        let eu = backend.eraseUnit
        let unitCount = min(roundUp(upTo, to: eu), backend.size) / eu
        let trustBlank = !backend.eraseEvenIfBlank
        var u = 0
        var first = true
        while u < unitCount {
            let blank = trustBlank && backend.withContents { isBlank($0, from: u * eu, to: (u + 1) * eu) }
            if blank { u += 1; continue }
            var end = u + 1
            while end < unitCount {
                let b = trustBlank && backend.withContents { isBlank($0, from: end * eu, to: (end + 1) * eu) }
                if b { break }
                end += 1
            }
            if !backend.erase(offset: u * eu, length: (end - u) * eu) {
                return first ? .failedFirst : .failed
            }
            first = false
            u = end
        }
        return .ok
    }
}

/// Two equal banks in one backend region, with bounds and alignment checks,
/// for BTstack's `hal_flash_bank_t` (the C-callable thunks live in the
/// port). Out-of-range and misaligned calls are silent no-ops, matching
/// what BTstack's own bank ports do.
struct FlashBankPair<Backend: FlashBackend> {
    private let backend: Backend
    private let journal: BondEraseJournal<Backend>?
    let bankSize: UInt32

    /// nil unless the region is exactly two equal banks of whole erase units.
    /// A usable `journal` backend (see `BondEraseJournal`) makes every bank
    /// erase crash-safe; an unusable one is ignored.
    init?(backend: Backend, journal: Backend? = nil) {
        let eu = backend.eraseUnit
        let pu = backend.programUnit
        guard eu > 0, pu > 0, eu % pu == 0, backend.size > 0, backend.size % (2 * eu) == 0 else { return nil }
        self.backend = backend
        self.bankSize = UInt32(backend.size / 2)
        #if SMK_NO_BOND_JOURNAL
        self.journal = nil // stm32wb: never journals; keeps the journal code out of the image
        #else
        self.journal = journal.flatMap { BondEraseJournal(backend: $0) }
        #endif
    }

    /// Erases one bank, recording it in the journal first when there is one.
    /// If the journal itself cannot be written, the erase still happens
    /// (no worse than having no journal).
    private func journaledErase(bank: Int) -> Bool {
        let bs = Int(bankSize)
        #if SMK_NO_BOND_JOURNAL
        return backend.erase(offset: bank * bs, length: bs)
        #else
        guard let journal else { return backend.erase(offset: bank * bs, length: bs) }
        let slot = journal.begin(bank: bank)
        let ok = backend.erase(offset: bank * bs, length: bs)
        if ok, let slot { return journal.finish(slot: slot) }
        return ok
        #endif
    }

    /// Boot-time recovery of a bank erase a power loss (or a failed "done"
    /// write) left unfinished. Must run AFTER BTstack's TLV init, with
    /// BTstack's chosen `currentBank`: if the erase succeeded but "done" could
    /// not be written, BTstack went on to migrate into that bank, so it holds
    /// the live bonds, and re-erasing it at boot would destroy them.
    /// - pending bank == `currentBank`: BTstack picked it, so its erase had
    ///   completed and a valid header followed. Do not erase; close the record
    ///   with a fresh started+done slot (not by re-programming the failed unit).
    /// - pending bank is the other one (or `currentBank` is not 0/1): erase it
    ///   again (journaled).
    /// Accepted residual: on a first boot with no valid bank, a torn erase of
    /// bank 0 can become current (needs a power loss during BTstack's own
    /// bank-0 init erase of a non-blank page).
    /// True if the journal had a pending record.
    @discardableResult
    func recoverInterruptedErase(currentBank: Int) -> Bool {
        #if SMK_NO_BOND_JOURNAL
        return false
        #else
        guard let journal, let bank = journal.pendingBank() else { return false }
        if bank == currentBank {
            if let slot = journal.begin(bank: bank) { _ = journal.finish(slot: slot) }
        } else {
            _ = journaledErase(bank: bank)
        }
        return true
        #endif
    }

    var alignment: UInt32 { UInt32(backend.programUnit) }

    func erase(bank: Int) {
        guard bank == 0 || bank == 1 else { return }
        _ = journaledErase(bank: bank)
    }

    /// Erases `bank` only if it is not already blank. BTstack's migration skips
    /// its own erase when the target is blank, so a blank spare bank means the
    /// next migration needs no runtime erase (which CPU2 may refuse while a
    /// connection is up). Returns false only if an erase was needed and failed.
    @discardableResult
    func eraseIfNotBlank(bank: Int) -> Bool {
        guard bank == 0 || bank == 1 else { return true }
        let bs = Int(bankSize)
        let blank = backend.withContents { isBlank($0, from: bank * bs, to: (bank + 1) * bs) }
        return blank || journaledErase(bank: bank)
    }

    /// Reads the whole region once and folds it into an XOR. A backend whose
    /// `withContents` repairs unreadable (ECC-torn) units does so during this
    /// pass, before BTstack picks a bank. The caller must keep the result
    /// observable so the reads are not optimised away.
    func scrub() -> UInt8 {
        backend.withContents { contents in
            var x: UInt8 = 0
            for i in 0..<contents.count { x ^= contents[i] }
            return x
        }
    }

    func read(bank: Int, offset: Int, into out: UnsafeMutableRawBufferPointer) {
        guard bank == 0 || bank == 1, offset >= 0, offset + out.count <= Int(bankSize) else { return }
        let base = bank * Int(bankSize) + offset
        backend.withContents { contents in
            for i in 0..<out.count { out[i] = contents[base + i] }
        }
    }

    func write(bank: Int, offset: Int, _ data: Span<UInt8>) {
        let pu = backend.programUnit
        guard bank == 0 || bank == 1, offset >= 0, offset + data.count <= Int(bankSize),
              offset % pu == 0, data.count % pu == 0, data.count > 0 else { return }
        _ = backend.program(offset: bank * Int(bankSize) + offset, data)
    }
}

/// Crash-safe bond-bank erases for a backend whose partial erase can leave
/// cells that read 0xFF but are under-erased (nRF52840). One erase unit holds
/// an append-only list of slots, each two program units: "started" (magic +
/// bank) then "done" (magic). A bank erase writes "started", erases, writes
/// "done". After a power loss, a last slot with "started" but no "done" means
/// that bank's erase may be incomplete, so it is erased again. When the page
/// is full it is erased (unjournaled) and the list starts over.
/// Design: docs/superpowers/specs/2026-12-04-bond-bank-robustness-design.md
struct BondEraseJournal<Backend: FlashBackend> {
    private let backend: Backend
    private let pu: Int
    private let slotCount: Int

    /// nil unless the region is whole erase units and holds at least one slot.
    init?(backend: Backend) {
        let eu = backend.eraseUnit
        let pu = backend.programUnit
        guard eu > 0, pu >= 4, eu % pu == 0, backend.size > 0, backend.size % eu == 0,
              backend.size >= 2 * pu else { return nil }
        self.backend = backend
        self.pu = pu
        self.slotCount = backend.size / (2 * pu)
    }

    /// "started": 'S', 'T', bank, ~bank, then 0xFF padding to the program unit.
    private func startedUnit(bank: Int) -> [UInt8] {
        var u = [UInt8](repeating: 0xFF, count: pu)
        u[0] = 0x53; u[1] = 0x54; u[2] = UInt8(bank); u[3] = ~UInt8(bank)
        return u
    }

    /// "done": 'D', 'N', 0xA5, 0x5A, then 0xFF padding.
    private func doneUnit() -> [UInt8] {
        var u = [UInt8](repeating: 0xFF, count: pu)
        u[0] = 0x44; u[1] = 0x4E; u[2] = 0xA5; u[3] = 0x5A
        return u
    }

    private func unitIsBlank(_ c: Span<UInt8>, at off: Int) -> Bool {
        for i in 0..<pu where c[off + i] != 0xFF { return false }
        return true
    }

    /// First slot whose "started" unit is blank, nil when the page is full.
    /// A torn record is not blank, so it is skipped, never reused.
    func nextSlot() -> Int? {
        backend.withContents { c in
            var k = 0
            while k < slotCount {
                if unitIsBlank(c, at: k * 2 * pu) { return k }
                k += 1
            }
            return nil
        }
    }

    /// The bank whose last journaled erase began but is not known to have
    /// finished, else nil. Garbage records (bad magic) count as nothing.
    func pendingBank() -> Int? {
        let last = (nextSlot() ?? slotCount) - 1
        guard last >= 0 else { return nil }
        let started = startedUnit(bank: 0)
        return backend.withContents { c -> Int? in
            let o = last * 2 * pu
            guard c[o] == started[0], c[o + 1] == started[1], c[o + 3] == ~c[o + 2],
                  c[o + 2] == 0 || c[o + 2] == 1 else { return nil }
            let d = doneUnit()
            var finished = true
            for i in 0..<4 where c[o + pu + i] != d[i] { finished = false }
            return finished ? nil : Int(c[o + 2])
        }
    }

    /// Records "started" for `bank` and returns its slot, wrapping a full
    /// page first. nil if the journal could not be written.
    func begin(bank: Int) -> Int? {
        var slot = nextSlot()
        if slot == nil {
            // Accepted residual: power loss during this page erase.
            guard backend.erase(offset: 0, length: backend.size) else { return nil }
            slot = 0
        }
        guard let k = slot, backend.program(offset: k * 2 * pu, startedUnit(bank: bank).span) else { return nil }
        return k
    }

    func finish(slot: Int) -> Bool {
        backend.program(offset: slot * 2 * pu + pu, doneUnit().span)
    }
}

/// Decides when to blank the spare bond bank from the main loop, so a later
/// migration finds its target blank and needs no runtime erase (which CPU2
/// may refuse during a connection on stm32wb). Pure: the port supplies the
/// facts and does the erase. The spare is cleaned once per current bank, only
/// while no BLE link is up, with a backoff after a failed attempt.
struct SpareBankMaintainer {
    static let backoffMs: UInt32 = 10_000
    private var cleanedFor = -1
    private var retryAt: UInt32 = 0
    private var backingOff = false

    init() {}

    /// The spare of `current` is known blank (boot-time erase succeeded).
    mutating func noteCleaned(current: Int) {
        cleanedFor = current
        backingOff = false
    }

    /// The bank to erase now, or nil. `currentBank` is BTstack's active bank
    /// (anything but 0/1 means no bond storage: nothing to do).
    mutating func nextErase(currentBank: Int, connected: Bool, nowMs: UInt32) -> Int? {
        guard currentBank == 0 || currentBank == 1, currentBank != cleanedFor, !connected else { return nil }
        if backingOff {
            // Wrap-safe "now >= retryAt".
            guard Int32(bitPattern: nowMs &- retryAt) >= 0 else { return nil }
        }
        return 1 - currentBank
    }

    mutating func finished(currentBank: Int, ok: Bool, nowMs: UInt32) {
        if ok {
            noteCleaned(current: currentBank)
        } else {
            backingOff = true
            retryAt = nowMs &+ Self.backoffMs
        }
    }
}
