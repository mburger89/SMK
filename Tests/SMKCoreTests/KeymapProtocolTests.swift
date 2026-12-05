import Testing
@testable import SMKCore

// smk_keymap_dispatch_packet's real storage (platformKeymapStorage) only
// exists on embedded targets (see KeymapProtocol.swift), so these tests
// exercise smkKeymapDispatchPacket(...) directly with a FakeKeymapStorage
// that records every call.

private func packet(_ bytes: [UInt8]) -> [UInt8] {
    var p = bytes
    while p.count < smkKeymapPacketLen { p.append(0) }
    return p
}

private func untouched(_ s: FakeKeymapStorage, except: Set<String> = []) {
    if !except.contains("begin") { #expect(s.begun.isEmpty, "beginWrite should not have been called") }
    if !except.contains("chunk") { #expect(s.chunks.isEmpty, "writeChunk should not have been called") }
    if !except.contains("commit") { #expect(s.commits.isEmpty, "commit should not have been called") }
    if !except.contains("erase") { #expect(s.erased == 0, "erase should not have been called") }
}

private func run(_ pkt: [UInt8], _ s: FakeKeymapStorage, filler: UInt8 = 0xFF,
                 caps: () -> (macroBytes: UInt16, macroSlots: UInt8, keymapMaxLen: UInt16)
                    = { Issue.record("caps should not have been called"); return (0, 0, 0) }) -> [UInt8] {
    var response = [UInt8](repeating: filler, count: smkKeymapPacketLen)
    var out = response.mutableSpan
    smkKeymapDispatchPacket(pkt.span, &out, storage: s, caps: caps)
    return response
}

@Test func dispatchBeginCallsBeginWriteWithDecodedTotalLen() {
    let s = FakeKeymapStorage()
    let response = run(packet([smkKeymapOpBegin, 0x34, 0x12]), s) // totalLen = 0x1234 LE

    #expect(s.begun == [0x1234])
    untouched(s, except: ["begin"])
    #expect(response[0] == 0x00) // status OK
    #expect(response[1] == smkKeymapOpBegin)
}

@Test func dispatchChunkOversizedLenShortCircuitsWithoutCallingWriteChunk() {
    // smkKeymapPacketLen (32) - 4 header bytes = 28 max data bytes.
    let s = FakeKeymapStorage()
    let response = run(packet([smkKeymapOpChunk, 0x00, 0x00, 29]), s)

    untouched(s)
    #expect(response[0] == 0x01) // status ERR
    #expect(response[1] == smkKeymapOpChunk)
}

@Test func dispatchChunkAtMaxLenCallsWriteChunkWithDecodedArgs() {
    let s = FakeKeymapStorage()
    var header: [UInt8] = [smkKeymapOpChunk, 0x02, 0x00, 28] // offset = 2, chunkLen = 28
    header.append(contentsOf: (0..<28).map { UInt8($0) })
    let response = run(packet(header), s)

    #expect(s.chunks.count == 1)
    #expect(s.chunks[0].0 == 2)
    #expect(s.chunks[0].1.count == 28)
    #expect(s.chunks[0].1[0] == 0)
    untouched(s, except: ["chunk"])
    #expect(response[0] == 0x00) // status OK
}

@Test func dispatchCommitCallsCommitWithDecodedCrc32() {
    let s = FakeKeymapStorage()
    let response = run(packet([smkKeymapOpCommit, 0x26, 0x39, 0xF4, 0xCB]), s) // 0xCBF43926 LE

    #expect(s.commits == [0xCBF4_3926])
    untouched(s, except: ["commit"])
    #expect(response[0] == 0x00) // status OK
}

@Test func dispatchEraseCallsEraseAndAlwaysReportsOk() {
    let s = FakeKeymapStorage()
    let response = run(packet([smkKeymapOpErase]), s)

    #expect(s.erased == 1)
    untouched(s, except: ["erase"])
    #expect(response[0] == 0x00) // status OK
    #expect(response[1] == smkKeymapOpErase)
}

@Test func dispatchRoutesEveryOpcodeToStorage() {
    let s = FakeKeymapStorage()
    _ = run(packet([smkKeymapOpBegin, 16, 0]), s)
    _ = run(packet([smkKeymapOpChunk, 0x00, 0x00, 2, 7, 8]), s)
    _ = run(packet([smkKeymapOpCommit, 1, 0, 0, 0]), s)
    _ = run(packet([smkKeymapOpErase]), s)

    #expect(s.begun == [16])
    #expect(s.chunks.count == 1)
    #expect(s.chunks[0].0 == 0)
    #expect(s.chunks[0].1 == [7, 8])
    #expect(s.commits == [1])
    #expect(s.erased == 1)
}

@Test func dispatchReportsStorageFailureAsErr() {
    let s = FakeKeymapStorage()
    s.beginResult = -1
    s.chunkResult = -1
    s.commitResult = -1
    #expect(run(packet([smkKeymapOpBegin, 1, 0]), s)[0] == 0x01)
    #expect(run(packet([smkKeymapOpChunk, 0, 0, 1, 9]), s)[0] == 0x01)
    #expect(run(packet([smkKeymapOpCommit, 0, 0, 0, 0]), s)[0] == 0x01)
}

@Test func dispatchUnknownOpcodeReturnsErrWithoutCallingAnyStorageOp() {
    let s = FakeKeymapStorage()
    let response = run(packet([0xFF]), s)

    untouched(s)
    #expect(response[0] == 0x01) // status ERR
    #expect(response[1] == 0xFF)
}

@Test func dispatchZeroesResponseBufferBeforeWriting() {
    let s = FakeKeymapStorage()
    let response = run(packet([smkKeymapOpErase]), s, filler: 0xAB)

    // Everything past byte 1 (status/opcode) must be zeroed, not left at
    // the caller's stale 0xAB filler.
    #expect(response[2...].allSatisfy { $0 == 0 })
}

@Test func dispatchCapsReturnsMacroAndKeymapCapacityLittleEndian() {
    let s = FakeKeymapStorage()
    let response = run(packet([smkKeymapOpCaps]), s,
                       caps: { (macroBytes: 0x1234, macroSlots: 7, keymapMaxLen: 0xABCD) })

    untouched(s)
    #expect(response[0] == 0x00) // status OK
    #expect(response[1] == smkKeymapOpCaps)
    #expect(response[2] == 0x34) // macroBytes low byte
    #expect(response[3] == 0x12) // macroBytes high byte
    #expect(response[4] == 7) // macroSlots
    #expect(response[5] == 0xCD) // keymapMaxLen low byte
    #expect(response[6] == 0xAB) // keymapMaxLen high byte
}

// Pins the real values every port's `caps` closure supplies (via
// `smk_keymap_dispatch_packet`, the `@c` entry point, which itself only
// compiles for embedded targets and so isn't host-testable directly).
// macroBytes and keymapMaxLen are the same shared payload budget rather than
// a macro-only allowance -- see smkKeymapRealCaps's doc comment for why
// that's intentional, not a bug. macroSlots is UInt8.max (255), one short of
// the true 256-value id space a one-byte slot can hold, because 256 itself
// does not fit in the UInt8 wire field.
@Test func realCapsReportsSharedPayloadBudgetAndMaxSlotId() {
    let (macroBytes, macroSlots, keymapMaxLen) = smkKeymapRealCaps()

    #expect(macroBytes == UInt16(smkKeymapMaxLen))
    #expect(keymapMaxLen == UInt16(smkKeymapMaxLen))
    #expect(macroBytes == keymapMaxLen)
    #expect(macroSlots == UInt8.max)
}

@Test func dispatchCapsWithRealSupplierEncodesSharedBudgetLittleEndian() {
    let s = FakeKeymapStorage()
    let response = run(packet([smkKeymapOpCaps]), s, caps: smkKeymapRealCaps)

    untouched(s)
    let maxLen = UInt16(smkKeymapMaxLen) // 4085 = 0x0FF5
    #expect(response[0] == 0x00) // status OK
    #expect(response[2] == UInt8(maxLen & 0xFF)) // macroBytes low byte
    #expect(response[3] == UInt8((maxLen >> 8) & 0xFF)) // macroBytes high byte
    #expect(response[4] == 0xFF) // macroSlots
    #expect(response[5] == UInt8(maxLen & 0xFF)) // keymapMaxLen low byte
    #expect(response[6] == UInt8((maxLen >> 8) & 0xFF)) // keymapMaxLen high byte
}

@Test func chunkPassesExactlyChunkLenBytesAsASpan() {
    let s = FakeKeymapStorage()
    _ = run(packet([smkKeymapOpChunk, 0x00, 0x00, 3, 0xAA, 0xBB, 0xCC, 0xDD]), s)
    #expect(s.chunks.count == 1)
    #expect(s.chunks[0].1 == [0xAA, 0xBB, 0xCC])
}
