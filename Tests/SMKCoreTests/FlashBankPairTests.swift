import Testing
@testable import SMKCore

@Suite struct FlashBankPairTests {
    private static func bytes(_ n: Int, _ v: UInt8) -> [UInt8] { [UInt8](repeating: v, count: n) }

    @Test func geometry() {
        let wb = FlashBankPair(backend: NorFlashFake(.init(programUnit: 8, eraseUnit: 4096, size: 8192)))!
        #expect(wb.bankSize == 4096 && wb.alignment == 8)
        let f = FlashBankPair(backend: NorFlashFake(.init(programUnit: 4, eraseUnit: 4096, size: 16384)))!
        #expect(f.bankSize == 8192 && f.alignment == 4)
    }

    @Test func rejectsOddGeometry() {
        #expect(FlashBankPair(backend: NorFlashFake(.init(programUnit: 4, eraseUnit: 4096, size: 4096))) == nil)
        #expect(FlashBankPair(backend: NorFlashFake(.init(programUnit: 4, eraseUnit: 4096, size: 12288))) == nil)
    }

    @Test func readWriteWithinEachBank() {
        let fake = NorFlashFake(.init(programUnit: 8, eraseUnit: 4096, size: 8192))
        let pair = FlashBankPair(backend: fake)!
        pair.write(bank: 0, offset: 16, [1, 2, 3, 4, 5, 6, 7, 8].span)
        pair.write(bank: 1, offset: 0, [9, 9, 9, 9, 9, 9, 9, 9].span)
        var out = [UInt8](repeating: 0, count: 8)
        out.withUnsafeMutableBytes { pair.read(bank: 0, offset: 16, into: $0) }
        #expect(out == [1, 2, 3, 4, 5, 6, 7, 8])
        out.withUnsafeMutableBytes { pair.read(bank: 1, offset: 0, into: $0) }
        #expect(out == Self.bytes(8, 9))
        #expect(fake.bytes[4096] == 9)
    }

    @Test func outOfBoundsAndMisalignedWritesAreNoOps() {
        let fake = NorFlashFake(.init(programUnit: 8, eraseUnit: 4096, size: 8192))
        let pair = FlashBankPair(backend: fake)!
        pair.write(bank: 0, offset: 4096 - 8, Self.bytes(16, 1).span)   // spills past the bank
        pair.write(bank: 2, offset: 0, Self.bytes(8, 1).span)           // no such bank
        pair.write(bank: 0, offset: 4, Self.bytes(8, 1).span)           // misaligned offset
        pair.write(bank: 0, offset: 0, Self.bytes(5, 1).span)           // misaligned length
        pair.write(bank: 0, offset: -8, Self.bytes(8, 1).span)
        #expect(fake.opCount == 0)
        var out = [UInt8](repeating: 0x55, count: 16)
        out.withUnsafeMutableBytes { pair.read(bank: 0, offset: 4096 - 8, into: $0) }
        #expect(out == Self.bytes(16, 0x55)) // untouched
    }

    @Test func eraseIfNotBlankSkipsABlankBank() {
        let fake = NorFlashFake(.init(programUnit: 8, eraseUnit: 4096, size: 8192))
        let pair = FlashBankPair(backend: fake)!
        pair.write(bank: 0, offset: 0, Self.bytes(8, 1).span)
        #expect(pair.eraseIfNotBlank(bank: 1))
        #expect(fake.erases == 0)
        #expect(pair.eraseIfNotBlank(bank: 0))
        #expect(fake.erases == 1 && fake.bytes[0] == 0xFF)
        #expect(pair.eraseIfNotBlank(bank: 5)) // no such bank: nothing to do
        #expect(fake.erases == 1)
    }

    @Test func eraseIfNotBlankReportsAFailedErase() {
        let fake = NorFlashFake(.init(programUnit: 8, eraseUnit: 4096, size: 8192))
        let pair = FlashBankPair(backend: fake)!
        pair.write(bank: 1, offset: 4088, Self.bytes(8, 7).span)
        fake.failFromOp = fake.opCount
        #expect(!pair.eraseIfNotBlank(bank: 1))
    }

    @Test func scrubReadsEveryByteOnce() {
        let fake = NorFlashFake(.init(programUnit: 8, eraseUnit: 4096, size: 8192))
        let pair = FlashBankPair(backend: fake)!
        pair.write(bank: 1, offset: 8, [1, 2, 4, 8, 16, 32, 64, 128].span)
        // The 8184 untouched 0xFF bytes cancel in pairs; the written bytes XOR to 0xFF.
        #expect(pair.scrub() == 0xFF)
        pair.write(bank: 0, offset: 0, [3, 0, 0, 0, 0, 0, 0, 0].span)
        #expect(pair.scrub() == 0xFC)
    }

    @Test func eraseTouchesOnlyItsBank() {
        let fake = NorFlashFake(.init(programUnit: 8, eraseUnit: 4096, size: 8192))
        let pair = FlashBankPair(backend: fake)!
        pair.write(bank: 0, offset: 0, Self.bytes(8, 1).span)
        pair.write(bank: 1, offset: 0, Self.bytes(8, 2).span)
        pair.erase(bank: 0)
        #expect(fake.bytes[0] == 0xFF && fake.bytes[4096] == 2)
        pair.erase(bank: 7)
        #expect(fake.bytes[4096] == 2)
    }

    @Test func zeroWriteOverProgrammedUnitIsAllowed() {
        let fake = NorFlashFake(.init(programUnit: 4, eraseUnit: 4096, size: 8192))
        fake.allowsZeroRewrite = true
        let pair = FlashBankPair(backend: fake)!
        pair.write(bank: 0, offset: 0, Self.bytes(4, 0x42).span)
        pair.write(bank: 0, offset: 0, Self.bytes(4, 0).span) // TLV delete
        #expect(fake.violations.isEmpty)
        #expect(fake.bytes[0..<4] == [0, 0, 0, 0])
    }
}
