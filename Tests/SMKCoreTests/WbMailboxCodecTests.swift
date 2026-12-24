import Testing
@testable import SMKCore

// Expected values are copied from docs/superpowers/notes/stm32wb-mailbox-facts.md.

// Sheet section 11: the BLE_Init parameter block.
private let goldenBleInit: [UInt8] = [
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x01,
    0x3a, 0x79, 0x9c, 0x00, 0xf4, 0x01, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0x48, 0x01, 0x01, 0x01,
    0x00, 0x20, 0xd8, 0x06, 0x00, 0x03, 0x72, 0x06, 0x00, 0x00, 0x00, 0x00, 0x0d, 0x00, 0x04, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
]

// Sheet section 7, from the type byte on: type, code, length, sub-event 0x9200, payload.
private let readyEvent: [UInt8] = [0x12, 0xFF, 0x03, 0x00, 0x92, 0x00]

private func parse(_ bytes: [UInt8]) -> (opcode: UInt16, status: UInt8)? {
    bytes.withUnsafeBytes { wbParseCommandComplete($0) }
}

private func isReady(_ bytes: [UInt8]) -> Bool {
    bytes.withUnsafeBytes { wbIsReadyEvent($0) }
}

private func isCommandResponse(_ bytes: [UInt8]) -> Bool {
    bytes.withUnsafeBytes { wbIsBleCommandResponse($0) }
}

@Test func bleInitEncodesGoldenBytes() {
    var buf = [UInt8](repeating: 0xAA, count: WbBleInitParams.encodedLength)
    let n = buf.withUnsafeMutableBytes { WbBleInitParams.smkDefaults.encode(into: $0) }
    #expect(WbBleInitParams.encodedLength == 55)
    #expect(n == WbBleInitParams.encodedLength)
    #expect(buf == goldenBleInit)
}

@Test func bleInitRefusesShortBuffer() {
    var buf = [UInt8](repeating: 0xAA, count: WbBleInitParams.encodedLength - 1)
    let n = buf.withUnsafeMutableBytes { WbBleInitParams.smkDefaults.encode(into: $0) }
    #expect(n == 0)
    #expect(buf.allSatisfy { $0 == 0xAA })
}

@Test func opcodesAndTypesMatchSheet() {
    #expect(WbPacketType.bleCommand == 0x01)
    #expect(WbPacketType.aclData == 0x02)
    #expect(WbPacketType.bleEvent == 0x04)
    #expect(WbPacketType.systemCommand == 0x10)
    #expect(WbPacketType.systemResponse == 0x11)
    #expect(WbPacketType.systemEvent == 0x12)
    #expect(WbSystemOpcode.bleInit == 0xFC66)
    #expect(WbSystemOpcode.flashEraseActivity == 0xFC69)
    #expect(WbSystemOpcode.setFlashActivityControl == 0xFC73)
    #expect(WbSystemEvent.eventCode == 0xFF)
    #expect(WbSystemEvent.ready == 0x9200)
    #expect(WbEventCode.commandComplete == 0x0E)
    #expect(WbEventCode.commandStatus == 0x0F)
}

@Test func layoutMatchesSheet() {
    // Section 2: reference table.
    #expect(WbLayout.refTableSize == 40)
    #expect(WbLayout.refTableDeviceInfoOffset == 0x00)
    #expect(WbLayout.refTableBleTableOffset == 0x04)
    #expect(WbLayout.refTableThreadTableOffset == 0x08)
    #expect(WbLayout.refTableSystemTableOffset == 0x0C)
    #expect(WbLayout.refTableMemoryManagerTableOffset == 0x10)
    #expect(WbLayout.refTableTracesTableOffset == 0x14)
    #expect(WbLayout.refTableMacTableOffset == 0x18)
    #expect(WbLayout.refTableZigbeeTableOffset == 0x1C)
    #expect(WbLayout.refTableLldTestsTableOffset == 0x20)
    #expect(WbLayout.refTableBleLldTableOffset == 0x24)
    // BLE table.
    #expect(WbLayout.bleTableSize == 16)
    #expect(WbLayout.bleTableCommandBufferOffset == 0x00)
    #expect(WbLayout.bleTableCommandStatusBufferOffset == 0x04)
    #expect(WbLayout.bleTableEventQueueOffset == 0x08)
    #expect(WbLayout.bleTableAclDataBufferOffset == 0x0C)
    // System table.
    #expect(WbLayout.systemTableSize == 8)
    #expect(WbLayout.systemTableCommandBufferOffset == 0x00)
    #expect(WbLayout.systemTableEventQueueOffset == 0x04)
    // Memory manager table.
    #expect(WbLayout.memoryManagerTableSize == 28)
    #expect(WbLayout.memoryManagerTableBleSpareOffset == 0x00)
    #expect(WbLayout.memoryManagerTableSystemSpareOffset == 0x04)
    #expect(WbLayout.memoryManagerTableEventPoolOffset == 0x08)
    #expect(WbLayout.memoryManagerTableEventPoolSizeOffset == 0x0C)
    #expect(WbLayout.memoryManagerTableFreeQueueOffset == 0x10)
    #expect(WbLayout.memoryManagerTableTracesPoolOffset == 0x14)
    #expect(WbLayout.memoryManagerTableTracesPoolSizeOffset == 0x18)
    // Traces table and the unused tables (section 10, O8).
    #expect(WbLayout.tracesTableSize == 4)
    #expect(WbLayout.tracesTableQueueOffset == 0x00)
    #expect(WbLayout.threadTableSize == 16)
    #expect(WbLayout.macTableSize == 12)
    #expect(WbLayout.zigbeeTableSize == 12)
    #expect(WbLayout.lldTestsTableSize == 8)
    #expect(WbLayout.bleLldTableSize == 8)
    // Device info table.
    #expect(WbLayout.deviceInfoTableSize == 32)
    #expect(WbLayout.deviceInfoSafeBootVersionOffset == 0x00)
    #expect(WbLayout.deviceInfoFusVersionOffset == 0x04)
    #expect(WbLayout.deviceInfoFusMemorySizeOffset == 0x08)
    #expect(WbLayout.deviceInfoFusInfoOffset == 0x0C)
    #expect(WbLayout.deviceInfoWirelessVersionOffset == 0x10)
    #expect(WbLayout.deviceInfoWirelessMemorySizeOffset == 0x14)
    #expect(WbLayout.deviceInfoInfoStackOffset == 0x18)
    #expect(WbLayout.deviceInfoReservedOffset == 0x1C)
    // Section 3: list header.
    #expect(WbLayout.queueNodeSize == 8)
    #expect(WbLayout.queueNodeNextOffset == 0)
    #expect(WbLayout.queueNodePrevOffset == 4)
    // Section 4: packets.
    #expect(WbLayout.packetHeaderSize == 8)
    #expect(WbLayout.packetTypeOffset == 8)
    #expect(WbLayout.commandPacketOpcodeOffset == 9)
    #expect(WbLayout.commandPacketLengthOffset == 11)
    #expect(WbLayout.commandPacketParametersOffset == 12)
    #expect(WbLayout.eventPacketCodeOffset == 9)
    #expect(WbLayout.eventPacketLengthOffset == 10)
    #expect(WbLayout.eventPacketPayloadOffset == 11)
    #expect(WbLayout.aclPacketHandleOffset == 9)
    #expect(WbLayout.aclPacketLengthOffset == 11)
    #expect(WbLayout.aclPacketDataOffset == 13)
    #expect(WbLayout.maxParameterLength == 255)
    #expect(WbLayout.maxAclDataLength == 251)
    // Buffer sizes (sections 4 and 10).
    #expect(WbLayout.commandBufferSize == 267)
    #expect(WbLayout.commandStatusBufferSize == 15)
    #expect(WbLayout.eventPacketMaxSize == 266)
    #expect(WbLayout.eventPoolSize == 1340)
    #expect(WbLayout.systemCommandBufferSize == 267)
    #expect(WbLayout.spareEventBufferSize == 266)
    #expect(WbLayout.aclBufferSize == 264)
}

@Test func commandCompleteParses() {
    // type, code 0x0E, length 4, num 1, opcode 0xFC66, status
    let ok = parse([0x11, 0x0E, 0x04, 0x01, 0x66, 0xFC, 0x00])
    #expect(ok?.opcode == 0xFC66)
    #expect(ok?.status == 0x00)
    // The type byte's value is not checked, and the status is passed through.
    let odd = parse([0x00, 0x0E, 0x04, 0x01, 0x73, 0xFC, 0x12, 0xEE])
    #expect(odd?.opcode == 0xFC73)
    #expect(odd?.status == 0x12)
}

@Test func commandCompleteRejectsOtherShapes() {
    #expect(parse([0x11, 0x0F, 0x04, 0x00, 0x01, 0x66, 0xFC]) == nil)  // command status
    #expect(parse([0x11, 0x0E, 0x03, 0x01, 0x66, 0xFC, 0x00]) == nil)  // no status in length
    #expect(parse([0x11, 0x0E]) == nil)
    #expect(parse([]) == nil)
}

@Test func eventLengthBeyondBufferIsRejected() {
    var bytes: [UInt8] = [0x11, 0x0E, 200, 0x01, 0x66, 0xFC, 0x00, 0, 0, 0, 0, 0]
    #expect(parse(bytes) == nil)
    bytes = [0x12, 0xFF, 200, 0x00, 0x92, 0x00, 0, 0, 0, 0, 0, 0]
    #expect(!isReady(bytes))
    // One byte over the end.
    #expect(parse([0x11, 0x0E, 0x05, 0x01, 0x66, 0xFC, 0x00]) == nil)
    #expect(!isReady([0x12, 0xFF, 0x04, 0x00, 0x92, 0x00]))
}

@Test func readyEventRecognised() {
    #expect(isReady(readyEvent))
    #expect(!isReady([0x12, 0xFF, 0x03, 0x01, 0x92, 0x00]))  // 0x9201 error
    #expect(!isReady([0x12, 0xFF, 0x01, 0x00, 0x92, 0x00]))  // length too short for a sub-event
    #expect(!isReady([0x12, 0xFF]))
}

@Test func bleCommandResponsesAreRecognised() {
    #expect(isCommandResponse([0x04, 0x0E, 0x04, 0x01, 0x03, 0x0C, 0x00]))  // command complete
    #expect(isCommandResponse([0x04, 0x0F, 0x04, 0x00, 0x01, 0x06, 0x04]))  // command status
    #expect(!isCommandResponse([0x04, 0x05, 0x04, 0x00, 0x01, 0x00, 0x13]))  // another BLE event
    #expect(!isCommandResponse([0x02, 0x0E, 0x20, 0x00, 0x00]))  // ACL, handle byte 0x0E
    #expect(!isCommandResponse([0x04]))
}
