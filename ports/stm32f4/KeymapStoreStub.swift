// Runtime keymap store (STM32F4) — BUILD-ONLY STUB. No flash layout
// designed yet for this board (bring-up target only, not a real keyboard —
// see the design spec's Board section). Every operation is a no-op /
// "nothing stored" placeholder, NOT a real implementation. Mirrors
// ports/nrf52840/KeymapStoreStub.swift exactly.

struct StubKeymapStorage: KeymapStorage {
    func load(into buf: inout MutableSpan<UInt8>) -> Int? {
        nil // no stored keymap
    }

    func erase() {
        // no-op: nothing is ever stored yet
    }

    func beginWrite(totalLength: UInt16) -> Int32 {
        -1
    }

    func writeChunk(offset: UInt16, _ data: Span<UInt8>) -> Int32 {
        -1
    }

    func commit(crc32: UInt32) -> Int32 {
        -1
    }
}

let platformKeymapStorage: any KeymapStorage = StubKeymapStorage()
