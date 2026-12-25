// STM32WB system commands to CPU2. Opcodes and parameters:
// docs/superpowers/notes/stm32wb-mailbox-facts.md, sections 7 and 10 (O1, O4,
// O6). Written from those facts, not derived from ST code. Time-out and the
// "unresponsive" latch live in WbSystemClient (Sources/SMKCore).
//
// Main context only, and not before CPU2 has reported Ready (sheet section 6).

nonisolated(unsafe) private var wbSystemClient = WbSystemClient(port: WbHardwareSystemPort())

/// Each call returns the command's status, 0 = success, 0xFF = no answer.
enum WbShci {
    static var isUnresponsive: Bool { wbSystemClient.isUnresponsive }

    static func bleInit() -> UInt8 {
        // WbBleInitParams.encodedLength bytes (section 10, O1).
        var block = InlineArray<55, UInt8>(repeating: 0)
        return withUnsafeMutableBytes(of: &block) { bytes in
            let length = WbBleInitParams.smkDefaults.encode(into: bytes)
            precondition(length == bytes.count)
            return wbSystemClient.send(opcode: WbSystemOpcode.bleInit, payload: UnsafeRawBufferPointer(bytes))
        }
    }

    /// Brackets a run of flash erases: 1 = on, 0 = off.
    static func flashEraseActivity(on: Bool) -> UInt8 {
        send(opcode: WbSystemOpcode.flashEraseActivity, byte: on ? 1 : 0)
    }

    /// Has CPU2 protect its radio timing with semaphore 7 (1) instead of
    /// PESD (0).
    static func setFlashActivityControlSem7() -> UInt8 {
        send(opcode: WbSystemOpcode.setFlashActivityControl, byte: 1)
    }

    private static func send(opcode: UInt16, byte: UInt8) -> UInt8 {
        var parameter = byte
        return withUnsafeBytes(of: &parameter) { wbSystemClient.send(opcode: opcode, payload: $0) }
    }
}

/// Non-zero once a system command has gone unanswered (FlashBackend.swift).
func smk_wb_cpu2_unresponsive() -> Int32 {
    WbShci.isUnresponsive ? 1 : 0
}
