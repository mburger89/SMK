import Testing
@testable import SMKCore

/// Bond-bank robustness: the erase journal (nRF) and the idle spare-erase
/// decision. Design: docs/superpowers/specs/2026-12-04-bond-bank-robustness-design.md
@Suite struct BondEraseJournalTests {
    private static let nrf = NorFlashFake.Geometry(programUnit: 4, eraseUnit: 4096, size: 4096)
    private static let banks = NorFlashFake.Geometry(programUnit: 4, eraseUnit: 4096, size: 8192)

    private static func make() -> (bank: NorFlashFake, journal: NorFlashFake) {
        let b = NorFlashFake(banks)
        let j = NorFlashFake(nrf)
        b.eraseEvenIfBlank = true
        b.interruptedEraseReadsBlank = true
        return (b, j)
    }

    private static func dirty(_ pair: FlashBankPair<NorFlashFake>, bank: Int) {
        pair.write(bank: bank, offset: 0, [1, 2, 3, 4].span)
    }

    @Test func slotMath() {
        let j = NorFlashFake(Self.nrf)
        let journal = BondEraseJournal(backend: j)!
        #expect(journal.nextSlot() == 0)
        #expect(journal.pendingBank() == nil)
        let s0 = journal.begin(bank: 1)
        #expect(s0 == 0)
        #expect(j.bytes[0..<4] == [0x53, 0x54, 1, 0xFE])
        #expect(journal.nextSlot() == 1)
        #expect(journal.pendingBank() == 1)
        #expect(journal.finish(slot: 0))
        #expect(journal.pendingBank() == nil)
        #expect(j.bytes[4..<8] == [0x44, 0x4E, 0xA5, 0x5A])
        // 4096 / 8 = 512 slots on nRF; slot 1 starts at byte 8.
        #expect(journal.begin(bank: 0) == 1)
        #expect(j.bytes[8] == 0x53 && j.bytes[10] == 0)
        #expect(journal.pendingBank() == 0)
    }

    @Test func rejectsUnusableJournal() {
        #expect(BondEraseJournal(backend: NorFlashFake(.init(programUnit: 4, eraseUnit: 4096, size: 4096))) != nil)
        // A pair ignores an unusable journal and still works.
        let b = NorFlashFake(Self.banks)
        let pair = FlashBankPair(backend: b, journal: NorFlashFake(.init(programUnit: 2, eraseUnit: 4096, size: 4096)))!
        pair.erase(bank: 0)
        #expect(b.erases == 1)
    }

    @Test func garbageRecordsAreIgnored() {
        let j = NorFlashFake(Self.nrf)
        let journal = BondEraseJournal(backend: j)!
        _ = j.program(offset: 0, [0x12, 0x34, 0x56, 0x78].span)
        #expect(journal.pendingBank() == nil)
        #expect(journal.nextSlot() == 1)
        // Torn "started" with a valid prefix but a bad bank complement.
        _ = j.program(offset: 8, [0x53, 0x54, 1, 0x00].span)
        #expect(journal.pendingBank() == nil)
        #expect(journal.nextSlot() == 2)
    }

    @Test func journaledEraseWritesStartedErasesThenDone() {
        let (b, j) = Self.make()
        let pair = FlashBankPair(backend: b, journal: j)!
        Self.dirty(pair, bank: 1)
        pair.erase(bank: 1)
        #expect(b.bytes[4096] == 0xFF)
        #expect(j.bytes[0..<8] == [0x53, 0x54, 1, 0xFE, 0x44, 0x4E, 0xA5, 0x5A])
        #expect(b.violations.isEmpty && j.violations.isEmpty)
    }

    @Test func blankBankSkipsTheJournalToo() {
        let (b, j) = Self.make()
        let pair = FlashBankPair(backend: b, journal: j)!
        #expect(pair.eraseIfNotBlank(bank: 0))
        #expect(j.opCount == 0 && b.erases == 0)
        Self.dirty(pair, bank: 0)
        #expect(pair.eraseIfNotBlank(bank: 0))
        #expect(j.programs == 2 && b.erases == 1)
    }

    @Test func fullJournalWrapsToSlotZero() {
        let (b, j) = Self.make()
        let pair = FlashBankPair(backend: b, journal: j)!
        for i in 0..<512 { pair.erase(bank: i % 2) }
        #expect(BondEraseJournal(backend: j)!.nextSlot() == nil)
        #expect(j.erases == 0)
        pair.erase(bank: 1) // 513th: erases the journal page, starts over
        #expect(j.erases == 1)
        #expect(BondEraseJournal(backend: j)!.nextSlot() == 1)
        #expect(j.bytes[2] == 1)
        #expect(j.violations.isEmpty)
        // A full page whose last record is unfinished is still recovered.
        let (b2, j2) = Self.make()
        let journal = BondEraseJournal(backend: j2)!
        for _ in 0..<511 { let s = journal.begin(bank: 0)!; _ = journal.finish(slot: s) }
        _ = journal.begin(bank: 1)
        #expect(journal.nextSlot() == nil)
        #expect(journal.pendingBank() == 1)
        #expect(FlashBankPair(backend: b2, journal: j2)!.recoverInterruptedErase(currentBank: 0))
        #expect(journal.nextSlot() == 1) // wrapped, then recorded the redo
    }

    @Test func recoveryRedoesAnInterruptedErase() {
        let (b, j) = Self.make()
        let pair = FlashBankPair(backend: b, journal: j)!
        Self.dirty(pair, bank: 0)
        b.tearAt(b.opCount, bytes: 0) // the erase is cut short: reads blank, under-erased
        pair.erase(bank: 0)
        #expect(b.underErased.contains(0))
        b.clearFaults()
        let rebooted = FlashBankPair(backend: b, journal: j)!
        #expect(rebooted.recoverInterruptedErase(currentBank: 1))
        #expect(b.underErased.isEmpty)
        rebooted.write(bank: 0, offset: 0, [9, 9, 9, 9].span)
        #expect(b.violations.isEmpty)
        // Recovery is done: a second boot has nothing to redo.
        #expect(!FlashBankPair(backend: b, journal: j)!.recoverInterruptedErase(currentBank: 1))
    }

    @Test func withoutAJournalAnInterruptedEraseIsTheOldGap() {
        let b = NorFlashFake(Self.banks)
        b.interruptedEraseReadsBlank = true
        let pair = FlashBankPair(backend: b)!
        Self.dirty(pair, bank: 0)
        b.tearAt(b.opCount, bytes: 0)
        pair.erase(bank: 0)
        b.clearFaults()
        pair.write(bank: 0, offset: 0, [9, 9, 9, 9].span)
        #expect(!b.violations.isEmpty) // programmed into an under-erased bank
        #expect(!pair.recoverInterruptedErase(currentBank: 1))
    }

    @Test func doneWriteFailureThenMigrationKeepsTheLiveBank() {
        let (b, j) = Self.make()
        let pair = FlashBankPair(backend: b, journal: j)!
        Self.dirty(pair, bank: 1)
        j.tearAt(j.opCount + 1, bytes: 0) // "started" ok, erase ok, "done" fails
        pair.erase(bank: 1)
        j.clearFaults()
        #expect(BondEraseJournal(backend: j)!.pendingBank() == 1)
        // BTstack migrates into bank 1: bonds and a header land there.
        pair.write(bank: 1, offset: 0, [0xAA, 0xBB, 0xCC, 0xDD].span)
        let rebooted = FlashBankPair(backend: b, journal: j)!
        #expect(rebooted.recoverInterruptedErase(currentBank: 1))
        #expect(b.bytes[4096..<4100] == [0xAA, 0xBB, 0xCC, 0xDD]) // intact
        #expect(BondEraseJournal(backend: j)!.pendingBank() == nil)
        #expect(!FlashBankPair(backend: b, journal: j)!.recoverInterruptedErase(currentBank: 1))
        #expect(b.violations.isEmpty && j.violations.isEmpty)
    }

    /// Power loss at every step of a journaled erase: the "started" program,
    /// the bank erase, the "done" program, each cut at several tear points.
    @Test(arguments: [0, 1, 2, 3, 4])
    func powerLossSweepAcrossAJournaledErase(step: Int) {
        // step 0..1: journal op 0 / 1 (started, done); 2..4: the bank erase.
        for tear in [0, 2] {
            let (b, j) = Self.make()
            let pair = FlashBankPair(backend: b, journal: j)!
            Self.dirty(pair, bank: 1)
            switch step {
            case 0: j.tearAt(j.opCount, bytes: tear)
            case 1: j.tearAt(j.opCount + 1, bytes: tear)
            case 2: b.tearAt(b.opCount, bytes: 0)
            case 3: b.failAfterOps(b.opCount) // erase refused outright
            default: b.tearAt(b.opCount, bytes: 4096)
            }
            pair.erase(bank: 1)
            b.clearFaults(); j.clearFaults()
            let rebooted = FlashBankPair(backend: b, journal: j)!
            rebooted.recoverInterruptedErase(currentBank: 0)
            // Whatever happened, nothing may be left under-erased, and a
            // program into either bank must be legal. Where the erase began
            // and its record exists, the bank is blank.
            #expect(b.underErased.isEmpty, "step \(step) tear \(tear)")
            let started = j.bytes[0] == 0x53
            if started { #expect(b.bytes[4096] == 0xFF, "step \(step) tear \(tear)") }
            rebooted.write(bank: 0, offset: 8, [7, 7, 7, 7].span)
            rebooted.erase(bank: 1)
            rebooted.write(bank: 1, offset: 0, [7, 7, 7, 7].span)
            #expect(b.violations.isEmpty, "step \(step) tear \(tear)")
        }
    }
}

@Suite struct SpareBankMaintainerTests {
    @Test func nothingToDoWithoutBondStorage() {
        var m = SpareBankMaintainer()
        #expect(m.nextErase(currentBank: -1, connected: false, nowMs: 0) == nil)
        #expect(m.nextErase(currentBank: 2, connected: false, nowMs: 0) == nil)
    }

    @Test func erasesTheSpareOncePerCurrentBank() {
        var m = SpareBankMaintainer()
        #expect(m.nextErase(currentBank: 0, connected: false, nowMs: 5) == 1)
        m.finished(currentBank: 0, ok: true, nowMs: 5)
        #expect(m.nextErase(currentBank: 0, connected: false, nowMs: 6) == nil)
        // A migration flips the current bank: the old one is the dirty spare.
        #expect(m.nextErase(currentBank: 1, connected: false, nowMs: 7) == 0)
        m.finished(currentBank: 1, ok: true, nowMs: 7)
        #expect(m.nextErase(currentBank: 1, connected: false, nowMs: 8) == nil)
    }

    @Test func bootTimeCleanSuppressesTheFirstErase() {
        var m = SpareBankMaintainer()
        m.noteCleaned(current: 1)
        #expect(m.nextErase(currentBank: 1, connected: false, nowMs: 0) == nil)
    }

    @Test func neverWhileConnected() {
        var m = SpareBankMaintainer()
        #expect(m.nextErase(currentBank: 0, connected: true, nowMs: 0) == nil)
        #expect(m.nextErase(currentBank: 0, connected: false, nowMs: 1) == 1)
    }

    @Test func failureBacksOffTenSeconds() {
        var m = SpareBankMaintainer()
        m.finished(currentBank: 0, ok: false, nowMs: 1000)
        #expect(m.nextErase(currentBank: 0, connected: false, nowMs: 1000) == nil)
        #expect(m.nextErase(currentBank: 0, connected: false, nowMs: 10_999) == nil)
        #expect(m.nextErase(currentBank: 0, connected: false, nowMs: 11_000) == 1)
        m.finished(currentBank: 0, ok: true, nowMs: 11_000)
        #expect(m.nextErase(currentBank: 0, connected: false, nowMs: 11_001) == nil)
    }

    @Test func backoffSurvivesTheClockWrapping() {
        var m = SpareBankMaintainer()
        let t: UInt32 = .max - 3_000
        m.finished(currentBank: 1, ok: false, nowMs: t)
        #expect(m.nextErase(currentBank: 1, connected: false, nowMs: t &+ 9_999) == nil)
        #expect(m.nextErase(currentBank: 1, connected: false, nowMs: t &+ 10_000) == 0)
        #expect(m.nextErase(currentBank: 1, connected: false, nowMs: 7_000) == 0) // past the wrap
    }
}
