// STM32WB CPU1/CPU2 mailbox: constants, shared-memory layout and packet codec.
// Pure logic, host-tested; no hardware access.
// Source of every value: docs/superpowers/notes/stm32wb-mailbox-facts.md
// (section numbers below; sections 10 and 11 override earlier ones). Written
// from those facts, not derived from ST code.

/// Mailbox packet type bytes (section 4).
enum WbPacketType {
    static let bleCommand: UInt8 = 0x01
    static let aclData: UInt8 = 0x02
    static let bleEvent: UInt8 = 0x04
    static let systemCommand: UInt8 = 0x10
    static let systemResponse: UInt8 = 0x11
    static let systemEvent: UInt8 = 0x12
}

/// HCI event codes of command responses (section 7).
enum WbEventCode {
    static let commandComplete: UInt8 = 0x0E
    static let commandStatus: UInt8 = 0x0F
}

/// System command opcodes (section 7).
enum WbSystemOpcode {
    static let bleInit: UInt16 = 0xFC66
    static let flashEraseActivity: UInt16 = 0xFC69
    static let setFlashActivityControl: UInt16 = 0xFC73
}

/// System channel events (section 7).
enum WbSystemEvent {
    /// HCI event code carrying every system event (vendor specific).
    static let eventCode: UInt8 = 0xFF
    /// Sub-event code of the Ready event.
    static let ready: UInt16 = 0x9200
}

/// Offsets and sizes of the shared tables, queues, packets and buffers, in bytes.
/// Computed, not stored: stored ones are all linked into the image, used or not.
enum WbLayout {
    // Reference table (section 2).
    static var refTableSize: Int { 40 }
    static var refTableDeviceInfoOffset: Int { 0x00 }
    static var refTableBleTableOffset: Int { 0x04 }
    static var refTableThreadTableOffset: Int { 0x08 }
    static var refTableSystemTableOffset: Int { 0x0C }
    static var refTableMemoryManagerTableOffset: Int { 0x10 }
    static var refTableTracesTableOffset: Int { 0x14 }
    static var refTableMacTableOffset: Int { 0x18 }
    static var refTableZigbeeTableOffset: Int { 0x1C }
    static var refTableLldTestsTableOffset: Int { 0x20 }
    static var refTableBleLldTableOffset: Int { 0x24 }

    // BLE table (section 2).
    static var bleTableSize: Int { 16 }
    static var bleTableCommandBufferOffset: Int { 0x00 }
    static var bleTableCommandStatusBufferOffset: Int { 0x04 }
    static var bleTableEventQueueOffset: Int { 0x08 }
    static var bleTableAclDataBufferOffset: Int { 0x0C }

    // System table (section 2).
    static var systemTableSize: Int { 8 }
    static var systemTableCommandBufferOffset: Int { 0x00 }
    static var systemTableEventQueueOffset: Int { 0x04 }

    // Memory manager table (section 2).
    static var memoryManagerTableSize: Int { 28 }
    static var memoryManagerTableBleSpareOffset: Int { 0x00 }
    static var memoryManagerTableSystemSpareOffset: Int { 0x04 }
    static var memoryManagerTableEventPoolOffset: Int { 0x08 }
    static var memoryManagerTableEventPoolSizeOffset: Int { 0x0C }
    static var memoryManagerTableFreeQueueOffset: Int { 0x10 }
    static var memoryManagerTableTracesPoolOffset: Int { 0x14 }
    static var memoryManagerTableTracesPoolSizeOffset: Int { 0x18 }

    // Traces table (section 2).
    static var tracesTableSize: Int { 4 }
    static var tracesTableQueueOffset: Int { 0x00 }

    // Tables this port does not use, reserved and zeroed (section 10, O8).
    static var threadTableSize: Int { 16 }
    static var macTableSize: Int { 12 }
    static var zigbeeTableSize: Int { 12 }
    static var lldTestsTableSize: Int { 8 }
    static var bleLldTableSize: Int { 8 }

    // Device info table, written by CPU2 (section 2; size: section 10, O9).
    static var deviceInfoTableSize: Int { 32 }
    static var deviceInfoSafeBootVersionOffset: Int { 0x00 }
    static var deviceInfoFusVersionOffset: Int { 0x04 }
    static var deviceInfoFusMemorySizeOffset: Int { 0x08 }
    static var deviceInfoFusInfoOffset: Int { 0x0C }
    static var deviceInfoWirelessVersionOffset: Int { 0x10 }
    static var deviceInfoWirelessMemorySizeOffset: Int { 0x14 }
    static var deviceInfoInfoStackOffset: Int { 0x18 }
    static var deviceInfoReservedOffset: Int { 0x1C }

    // Queue head and node header (section 3).
    static var queueNodeSize: Int { 8 }
    static var queueNodeNextOffset: Int { 0 }
    static var queueNodePrevOffset: Int { 4 }

    // Packets; offsets from the start of the list header (section 4).
    static var packetHeaderSize: Int { 8 }
    static var packetTypeOffset: Int { 8 }
    static var commandPacketOpcodeOffset: Int { 9 }
    static var commandPacketLengthOffset: Int { 11 }
    static var commandPacketParametersOffset: Int { 12 }
    static var eventPacketCodeOffset: Int { 9 }
    static var eventPacketLengthOffset: Int { 10 }
    static var eventPacketPayloadOffset: Int { 11 }
    static var aclPacketHandleOffset: Int { 9 }
    static var aclPacketLengthOffset: Int { 11 }
    static var aclPacketDataOffset: Int { 13 }
    static var maxParameterLength: Int { 255 }
    static var maxAclDataLength: Int { 251 }

    // Buffer sizes (section 4; this project's choices in section 10).
    static var commandBufferSize: Int { 267 }
    static var commandStatusBufferSize: Int { 15 }
    static var eventPacketMaxSize: Int { 266 }
    static var eventPoolSize: Int { 1340 }
    static var systemCommandBufferSize: Int { 267 }
    static var spareEventBufferSize: Int { 266 }
    static var aclBufferSize: Int { 264 }
}

/// The BLE_Init parameter block (sections 8, 10 O1 and 11), one property per
/// field in wire order.
struct WbBleInitParams {
    var bleBufferAddress: UInt32
    var bleBufferSize: UInt32
    var numGattAttributes: UInt16
    var numGattServices: UInt16
    var attValueArraySize: UInt16
    var numLink: UInt8
    var dataLengthExtension: UInt8
    var prepareWriteListSize: UInt8
    var mblockCount: UInt8
    var maxAttMtu: UInt16
    var slaveSca: UInt16
    var masterSca: UInt8
    var lseSource: UInt8
    var maxConnEventLength: UInt32
    var hseStartupTime: UInt16
    var viterbiMode: UInt8
    var options: UInt8
    var hardwareVersion: UInt8
    var maxCocInitiatorNbr: UInt8
    var minTxPower: Int8
    var maxTxPower: Int8
    var rxModelConfig: UInt8
    var maxAdvSetNbr: UInt8
    var maxAdvDataLen: UInt16
    var txPathCompens: Int16
    var rxPathCompens: Int16
    var bleCoreVersion: UInt8
    var optionsExtension: UInt8
    var maxAddEattBearers: UInt8
    var extraDataBuffer: UInt32
    var extraDataBufferSize: UInt32

    /// This project's values (section 11).
    static let smkDefaults = WbBleInitParams(
        bleBufferAddress: 0,
        bleBufferSize: 0,
        numGattAttributes: 0,
        numGattServices: 0,
        attValueArraySize: 0,
        numLink: 1,
        dataLengthExtension: 1,
        prepareWriteListSize: 0x3A,
        mblockCount: 0x79,
        maxAttMtu: 156,
        slaveSca: 500,
        masterSca: 0,
        lseSource: 0,
        maxConnEventLength: 0xFFFF_FFFF,
        hseStartupTime: 0x148,
        viterbiMode: 1,
        options: 0x01,
        hardwareVersion: 0,
        maxCocInitiatorNbr: 32,
        minTxPower: -40,
        maxTxPower: 6,
        rxModelConfig: 0,
        maxAdvSetNbr: 3,
        maxAdvDataLen: 1650,
        txPathCompens: 0,
        rxPathCompens: 0,
        bleCoreVersion: 13,
        optionsExtension: 0,
        maxAddEattBearers: 4,
        extraDataBuffer: 0,
        extraDataBufferSize: 0
    )

    static let encodedLength: Int = 55

    /// Writes the block packed and little-endian. Returns the bytes written,
    /// or 0 (nothing written) if `buffer` is too small.
    func encode(into buffer: UnsafeMutableRawBufferPointer) -> Int {
        guard buffer.count >= WbBleInitParams.encodedLength else { return 0 }
        var at = 0
        func put(_ value: UInt32, _ width: Int) {
            for i in 0..<width {
                buffer[at] = UInt8(truncatingIfNeeded: value >> (8 * i))
                at += 1
            }
        }
        put(bleBufferAddress, 4)
        put(bleBufferSize, 4)
        put(UInt32(numGattAttributes), 2)
        put(UInt32(numGattServices), 2)
        put(UInt32(attValueArraySize), 2)
        put(UInt32(numLink), 1)
        put(UInt32(dataLengthExtension), 1)
        put(UInt32(prepareWriteListSize), 1)
        put(UInt32(mblockCount), 1)
        put(UInt32(maxAttMtu), 2)
        put(UInt32(slaveSca), 2)
        put(UInt32(masterSca), 1)
        put(UInt32(lseSource), 1)
        put(maxConnEventLength, 4)
        put(UInt32(hseStartupTime), 2)
        put(UInt32(viterbiMode), 1)
        put(UInt32(options), 1)
        put(UInt32(hardwareVersion), 1)
        put(UInt32(maxCocInitiatorNbr), 1)
        put(UInt32(UInt8(bitPattern: minTxPower)), 1)
        put(UInt32(UInt8(bitPattern: maxTxPower)), 1)
        put(UInt32(rxModelConfig), 1)
        put(UInt32(maxAdvSetNbr), 1)
        put(UInt32(maxAdvDataLen), 2)
        put(UInt32(UInt16(bitPattern: txPathCompens)), 2)
        put(UInt32(UInt16(bitPattern: rxPathCompens)), 2)
        put(UInt32(bleCoreVersion), 1)
        put(UInt32(optionsExtension), 1)
        put(UInt32(maxAddEattBearers), 1)
        put(extraDataBuffer, 4)
        put(extraDataBufferSize, 4)
        return at
    }
}

// The three functions below take a packet's "serial" part: byte 0 is the type
// byte, then event code, payload length and payload. That is offset 0 of the
// system command buffer for a system response (section 10, O3), and the packet
// address + 8 for a queued event.

/// True if the event's own length byte keeps the whole event inside `serial`.
func wbEventFits(_ serial: UnsafeRawBufferPointer) -> Bool {
    serial.count >= 3 && 3 + Int(serial[2]) <= serial.count
}

/// Opcode and status of a command complete event, or nil for anything else.
/// The type byte's value is not checked (section 10, O3 and O13).
func wbParseCommandComplete(_ event: UnsafeRawBufferPointer) -> (opcode: UInt16, status: UInt8)? {
    // Payload: num packets (1), opcode (2), status (1) (section 7).
    guard wbEventFits(event), event[1] == WbEventCode.commandComplete, event[2] >= 4 else { return nil }
    let opcode = UInt16(event[4]) | UInt16(event[5]) << 8
    return (opcode, event[6])
}

/// True for the system channel's Ready event. Only the sub-event code is
/// checked, not the type, event code or payload byte (section 10, O13).
func wbIsReadyEvent(_ event: UnsafeRawBufferPointer) -> Bool {
    guard wbEventFits(event), event[2] >= 2 else { return false }
    return UInt16(event[3]) | UInt16(event[4]) << 8 == WbSystemEvent.ready
}

/// True for a BLE command complete or command status event, whose buffer is
/// not released (section 10, O5). The type byte is tested first: in an ACL
/// packet byte 1 is part of the connection handle.
func wbIsBleCommandResponse(_ serial: UnsafeRawBufferPointer) -> Bool {
    guard serial.count >= 2, serial[0] == WbPacketType.bleEvent else { return false }
    return serial[1] == WbEventCode.commandComplete || serial[1] == WbEventCode.commandStatus
}
