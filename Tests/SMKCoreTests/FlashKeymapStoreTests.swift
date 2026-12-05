import Testing
@testable import SMKCore

typealias Geo = NorFlashFake.Geometry

private func payload(_ n: Int, seed: UInt8) -> [UInt8] {
    (0..<n).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ Int(seed)) }
}

private func upload(_ store: FlashKeymapStore<NorFlashFake>, _ data: [UInt8], chunk: Int = 61) -> Int32 {
    var rc = store.beginWrite(totalLength: UInt16(data.count))
    if rc != 0 { return rc }
    var off = 0
    while off < data.count {
        let n = min(chunk, data.count - off)
        rc = store.writeChunk(offset: UInt16(off), Array(data[off..<off + n]).span)
        if rc != 0 { return rc }
        off += n
    }
    return store.commit(crc32: smkCrc32(data.span))
}

private func loaded(_ store: FlashKeymapStore<NorFlashFake>, capacity: Int = 5000) -> [UInt8]? {
    var buf = [UInt8](repeating: 0, count: capacity)
    var m = buf.mutableSpan
    guard let n = store.load(into: &m) else { return nil }
    return Array(buf[0..<n])
}

@Suite struct FlashKeymapStoreTests {
    @Test(arguments: NorFlashFake.geometries)
    func blankRegionLoadsNil(g: Geo) {
        let store = FlashKeymapStore(backend: NorFlashFake(g))
        #expect(loaded(store) == nil)
    }

    @Test(arguments: NorFlashFake.geometries)
    func roundTrip(g: Geo) {
        let fake = NorFlashFake(g)
        let data = payload(300, seed: 3)
        #expect(upload(FlashKeymapStore(backend: fake), data) == 0)
        #expect(loaded(FlashKeymapStore(backend: fake)) == data)
        let used = (11 + data.count + g.programUnit - 1) / g.programUnit * g.programUnit
        #expect(smkKeymapFrameValidate(fake.bytes.span) == data.count)
        #expect(fake.bytes[used...].allSatisfy { $0 == 0xFF })
        #expect(fake.violations.isEmpty)
    }

    /// A frame as the pre-F3 RP2040 store wrote it: stage zero-filled, header
    /// plus payload, zero padding to a whole 256-byte page, rest of the sector
    /// erased. The shared store must still load it and replace it.
    @Test
    func framesWrittenByTheOldRp2040StoreStillLoad() {
        let g = Geo(programUnit: 256, eraseUnit: 4096, size: 4096)
        let fake = NorFlashFake(g)
        let data = payload(300, seed: 9)
        var stage = [UInt8](repeating: 0, count: smkKeymapFrameLen)
        for i in 0..<data.count { stage[11 + i] = data[i] }
        var header = stage.mutableSpan
        smkKeymapFrameWriteHeader(&header, payloadLen: data.count, crc32: smkCrc32(data.span))
        let programLen = (11 + data.count + 255) / 256 * 256
        for i in 0..<programLen { fake.bytes[i] = stage[i] }

        let store = FlashKeymapStore(backend: fake)
        #expect(loaded(store) == data)

        let next = payload(500, seed: 4)
        #expect(upload(store, next) == 0)
        #expect(loaded(FlashKeymapStore(backend: fake)) == next)
        #expect(fake.violations.isEmpty)
    }

    @Test(arguments: NorFlashFake.geometries)
    func wrongCrcTouchesNothing(g: Geo) {
        let fake = NorFlashFake(g)
        let old = payload(100, seed: 1)
        #expect(upload(FlashKeymapStore(backend: fake), old) == 0)
        let erases = fake.erases, programs = fake.programs
        let store = FlashKeymapStore(backend: fake)
        let new = payload(120, seed: 9)
        #expect(store.beginWrite(totalLength: 120) == 0)
        #expect(store.writeChunk(offset: 0, new.span) == 0)
        #expect(store.commit(crc32: smkCrc32(new.span) ^ 1) == -1)
        #expect(fake.erases == erases && fake.programs == programs)
        #expect(loaded(FlashKeymapStore(backend: fake)) == old)
    }

    @Test(arguments: NorFlashFake.geometries)
    func commitWithoutBeginAndSecondCommit(g: Geo) {
        let store = FlashKeymapStore(backend: NorFlashFake(g))
        #expect(store.commit(crc32: 0) == -1)
        let data = payload(50, seed: 2)
        #expect(upload(store, data) == 0)
        #expect(store.commit(crc32: smkCrc32(data.span)) == -1) // stage released
    }

    @Test(arguments: NorFlashFake.geometries)
    func failedBeginEndsThePreviousUpload(g: Geo) {
        let store = FlashKeymapStore(backend: NorFlashFake(g))
        let data = payload(50, seed: 3)
        #expect(store.beginWrite(totalLength: UInt16(data.count)) == 0)
        #expect(store.writeChunk(offset: 0, data.span) == 0)
        #expect(store.beginWrite(totalLength: UInt16(smkKeymapMaxLen + 1)) == -1)
        #expect(store.writeChunk(offset: 0, [1].span) == -1) // old stage gone
        #expect(store.commit(crc32: smkCrc32(data.span)) == -1)
    }

    @Test(arguments: NorFlashFake.geometries)
    func eraseReleasesAnAbandonedUpload(g: Geo) {
        let store = FlashKeymapStore(backend: NorFlashFake(g))
        let data = payload(50, seed: 4)
        #expect(store.beginWrite(totalLength: UInt16(data.count)) == 0)
        #expect(store.writeChunk(offset: 0, data.span) == 0)
        store.erase()
        #expect(store.writeChunk(offset: 0, [1].span) == -1)
        #expect(store.commit(crc32: smkCrc32(data.span)) == -1)
    }

    @Test(arguments: NorFlashFake.geometries)
    func chunkAndBeginBounds(g: Geo) {
        let store = FlashKeymapStore(backend: NorFlashFake(g))
        #expect(store.beginWrite(totalLength: UInt16(smkKeymapMaxLen + 1)) == -1)
        #expect(store.writeChunk(offset: 0, [1].span) == -1) // no stage
        #expect(store.beginWrite(totalLength: 10) == 0)
        #expect(store.writeChunk(offset: 5, [UInt8](repeating: 0, count: 6).span) == -1)
        #expect(store.writeChunk(offset: 4, [UInt8](repeating: 0, count: 6).span) == 0)
    }

    @Test(arguments: NorFlashFake.geometries)
    func loadBoundIsPayloadPlusOne(g: Geo) {
        let fake = NorFlashFake(g)
        let data = payload(64, seed: 5)
        #expect(upload(FlashKeymapStore(backend: fake), data) == 0)
        let store = FlashKeymapStore(backend: fake)
        #expect(loaded(store, capacity: 64) == nil)
        #expect(loaded(store, capacity: 65) == data)
    }

    @Test(arguments: NorFlashFake.geometries)
    func magicUnitIsProgrammedLast(g: Geo) {
        let fake = NorFlashFake(g)
        #expect(upload(FlashKeymapStore(backend: fake), payload(400, seed: 4)) == 0)
        let last = fake.programCalls.last!
        #expect(last.offset == 0 && last.count == g.programUnit)
        // No overlap between program calls.
        var covered = Set<Int>()
        for c in fake.programCalls {
            for i in stride(from: c.offset, to: c.offset + c.count, by: g.programUnit) {
                #expect(covered.insert(i).inserted)
            }
        }
        #expect(fake.violations.isEmpty)
    }

    @Test(arguments: NorFlashFake.geometries)
    func eraseSkipsBlankUnits(g: Geo) {
        let fake = NorFlashFake(g)
        let store = FlashKeymapStore(backend: fake)
        store.erase()
        #expect(fake.erases == 0)
        #expect(upload(store, payload(80, seed: 6)) == 0)
        #expect(fake.erases == 0) // blank region: nothing to erase
        let before = fake.erases
        store.erase()
        #expect(fake.erases > before)
        #expect(loaded(FlashKeymapStore(backend: fake)) == nil)
        let again = fake.erases
        store.erase()
        #expect(fake.erases == again)
    }

    // nRF: a torn partial erase can leave cells that read 0xFF but are not
    // fully erased, so every unit about to be programmed is erased even when
    // it reads blank.
    @Test(arguments: NorFlashFake.geometries)
    func eraseEvenIfBlankErasesBlankUnits(g: Geo) {
        let fake = NorFlashFake(g)
        fake.eraseEvenIfBlank = true
        let store = FlashKeymapStore(backend: fake)
        #expect(upload(store, payload(80, seed: 6)) == 0)
        #expect(fake.erases >= 1) // blank region still erased before programming
        #expect(fake.violations.isEmpty)
        #expect(loaded(FlashKeymapStore(backend: fake)) == payload(80, seed: 6))
        let before = fake.erases
        store.erase()
        #expect(fake.erases > before)
        let again = fake.erases
        store.erase() // blank now, but still erased
        #expect(fake.erases > again)
    }

    // The exhaustive interruption test: for every op k of a COMMIT over an
    // old valid frame, a failure at k and a tear at k with any prefix length
    // must leave the new keymap, the old keymap (only if nothing was
    // modified) or nothing, never anything else.
    @Test(arguments: NorFlashFake.geometries, [(90, 300), (300, 90), (200, 200)])
    func interruptionIsSafe(g: Geo, sizes: (Int, Int)) {
        let old = payload(sizes.0, seed: 11)
        let new = payload(sizes.1, seed: 77)

        func fresh() -> NorFlashFake {
            let f = NorFlashFake(g)
            #expect(upload(FlashKeymapStore(backend: f), old) == 0)
            return f
        }
        let probe = fresh()
        let startOps = probe.opCount
        #expect(upload(FlashKeymapStore(backend: probe), new) == 0)
        let totalOps = probe.opCount - startOps

        func check(_ f: NorFlashFake, _ snapshot: [UInt8], _ what: String) {
            let r = loaded(FlashKeymapStore(backend: f))
            let ok = r == new || r == nil || (r == old && f.bytes == snapshot)
            #expect(ok, "\(what): loaded something unexpected")
            #expect(f.violations.isEmpty, "\(what): \(f.violations)")
        }

        for k in 0..<totalOps {
            let f = fresh()
            let snap = f.bytes
            f.failAfterOps(f.opCount + k)
            _ = upload(FlashKeymapStore(backend: f), new)
            check(f, snap, "fail at op \(k)")

            // Tear lengths: every small prefix plus a few large ones.
            let opLen = max(f.eraseCalls.last?.length ?? 0, g.eraseUnit)
            var tears = Array(0..<min(opLen, 70))
            tears += [opLen / 2, opLen - 1]
            for b in tears {
                let t = fresh()
                let s = t.bytes
                t.tearAt(t.opCount + k, bytes: b)
                _ = upload(FlashKeymapStore(backend: t), new)
                check(t, s, "tear at op \(k) after \(b) bytes")
            }
        }
    }

    @Test(arguments: NorFlashFake.geometries)
    func verifyMismatchLeavesRegionErased(g: Geo) {
        let fake = NorFlashFake(g)
        fake.flipBitOnProgramOp = 1
        #expect(upload(FlashKeymapStore(backend: fake), payload(300, seed: 8)) == -1)
        fake.clearFaults()
        #expect(loaded(FlashKeymapStore(backend: fake)) == nil)
        #expect(fake.bytes.allSatisfy { $0 == 0xFF })
    }

    @Test(arguments: NorFlashFake.geometries)
    func eraseFailureKeepsOldKeymap(g: Geo) {
        let fake = NorFlashFake(g)
        let old = payload(100, seed: 1)
        #expect(upload(FlashKeymapStore(backend: fake), old) == 0)
        fake.failAfterOps(fake.opCount)
        #expect(upload(FlashKeymapStore(backend: fake), payload(100, seed: 2)) == -1)
        fake.clearFaults()
        #expect(loaded(FlashKeymapStore(backend: fake)) == old)
    }

    @Test(arguments: NorFlashFake.geometries)
    func shorterFrameAfterLongerLoads(g: Geo) {
        let fake = NorFlashFake(g)
        let long = payload(1500, seed: 1), short = payload(40, seed: 2)
        let store = FlashKeymapStore(backend: fake)
        #expect(upload(store, long) == 0)
        #expect(upload(store, short) == 0)
        #expect(loaded(FlashKeymapStore(backend: fake)) == short)
        // Erase units the new frame does not touch keep the old frame's tail
        // (harmless: validation covers exactly `len`).
        let used = (11 + short.count + g.programUnit - 1) / g.programUnit * g.programUnit
        let untouched = (used + g.eraseUnit - 1) / g.eraseUnit * g.eraseUnit
        if untouched + 4 <= 11 + long.count {
            #expect(fake.bytes[untouched..<untouched + 4] == ArraySlice(long[(untouched - 11)..<(untouched - 11 + 4)]))
        }
        #expect(fake.violations.isEmpty)
    }

    @Test func unusableGeometryDisablesTheStore() {
        let small = NorFlashFake(Geo(programUnit: 4, eraseUnit: 1024, size: 2048))
        let store = FlashKeymapStore(backend: small)
        #expect(store.beginWrite(totalLength: 10) == -1)
        #expect(store.commit(crc32: 0) == -1)
        #expect(loaded(store) == nil)
        store.erase()
        #expect(small.opCount == 0)

        let misaligned = NorFlashFake(Geo(programUnit: 64, eraseUnit: 100, size: 4100))
        #expect(FlashKeymapStore(backend: misaligned).beginWrite(totalLength: 10) == -1)
    }
}
