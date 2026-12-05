// Runtime keymap store (ESP32-C6, NVS-backed) — Swift port of the former
// Sources/components/smk_keymap_store.c. Persists the framed
// {"layers":[...]} JSON blob uploaded over BLE so LayerEngine.loadKeymap
// has something to load besides the compiled default. CRC32/frame-format
// logic lives in Sources/SMKCore/KeymapFrame.swift, shared with RP2040's
// equivalent — only the NVS I/O itself is ESP32-C6-specific.
//
// NVS is already initialized by init_ble_hid() (Sources/components/
// ble_helper.c) before Main.swift reaches the keymap-load call site, so no
// separate init is needed here.
//
// `NVSKeymapStorage` is this target's KeymapStorage conformer, exported as
// `platformKeymapStorage`. Nothing outside the Swift module calls it;
// Sources/smk/Main.swift and Sources/SMKCore/KeymapProtocol.swift (both
// flat-compiled into this same module) use it same-module. No C prototypes
// in Sources/smk/Bridging.h either (see the comment there).

// nvs_open/nvs_get_blob/nvs_set_blob/nvs_erase_key/nvs_commit/nvs_close
// and the nvs_open_mode_t constants NVS_READONLY/NVS_READWRITE come straight
// from nvs.h, which Sources/smk/Bridging.h imports via nvs_flash.h — no
// hand-written @_extern(c, ...) declarations or mirrored enum values needed.
private let espOk: Int32 = 0 // ESP_OK

private var stage = InlineArray<4096, UInt8>(repeating: 0) // smkKeymapFrameLen
private var stageTotalLen: UInt16 = 0

struct NVSKeymapStorage: KeymapStorage {
    func load(into buf: inout MutableSpan<UInt8>) -> Int? {
        var handle: UInt32 = 0
        guard nvs_open("smk_kmap", NVS_READONLY, &handle) == espOk else { return nil }
        defer { nvs_close(handle) }

        // Stays a heap array: a 4 KB InlineArray here would land on the main
        // task's 8 KB stack, and this runs once at boot, never per report.
        var frame = [UInt8](repeating: 0, count: smkKeymapFrameLen)
        var frameLen = smkKeymapFrameLen
        guard frame.withUnsafeMutableBufferPointer({ nvs_get_blob(handle, "frame", $0.baseAddress, &frameLen) }) == espOk else {
            return nil
        }

        guard let payloadLen = smkKeymapFrameValidate(frame.span.extracting(0..<frameLen)) else {
            return nil
        }
        guard payloadLen + 1 <= buf.count else { return nil }

        for i in 0..<payloadLen { buf[i] = frame[11 + i] }
        return payloadLen
    }

    func erase() {
        var handle: UInt32 = 0
        guard nvs_open("smk_kmap", NVS_READWRITE, &handle) == espOk else { return }
        _ = nvs_erase_key(handle, "frame")
        _ = nvs_commit(handle)
        nvs_close(handle)
    }

    func beginWrite(totalLength totalLen: UInt16) -> Int32 {
        guard Int(totalLen) <= smkKeymapMaxLen else { return -1 }
        stageTotalLen = totalLen
        for i in 0..<stage.count { stage[i] = 0 }
        return 0
    }

    func writeChunk(offset: UInt16, _ data: Span<UInt8>) -> Int32 {
        guard Int(offset) + data.count <= Int(stageTotalLen) else { return -1 }
        for i in 0..<data.count { stage[11 + Int(offset) + i] = data[i] }
        return 0
    }

    func commit(crc32: UInt32) -> Int32 {
        guard smkCrc32(stage.span.extracting(11..<11 + Int(stageTotalLen))) == crc32 else { return -1 }

        var header = stage.mutableSpan
        smkKeymapFrameWriteHeader(&header, payloadLen: Int(stageTotalLen), crc32: crc32)

        var handle: UInt32 = 0
        guard nvs_open("smk_kmap", NVS_READWRITE, &handle) == espOk else { return -1 }
        defer { nvs_close(handle) }
        let writeLen = 11 + Int(stageTotalLen)
        guard stage.span.withUnsafeBufferPointer({ nvs_set_blob(handle, "frame", $0.baseAddress!, writeLen) }) == espOk else { return -1 }
        return (nvs_commit(handle) == espOk) ? 0 : -1
    }
}

let platformKeymapStorage: any KeymapStorage = NVSKeymapStorage()
