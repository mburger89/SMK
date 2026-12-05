// Storage backend for the runtime keymap store.
//
// Existential (`any KeymapStorage`) needs Swift 6.4 Embedded. Each target has
// one conformer, picked at build time by which store file it compiles; that
// file also exports `platformKeymapStorage`.

protocol KeymapStorage {
    /// Fills `buffer` with a validated payload and returns its length, or
    /// nil if nothing valid is stored. Keeps each store's existing bound
    /// (`payloadLen + 1 <= buffer.count`) exactly as it is today.
    func load(into buffer: inout MutableSpan<UInt8>) -> Int?
    func erase()
    func beginWrite(totalLength: UInt16) -> Int32
    func writeChunk(offset: UInt16, _ data: Span<UInt8>) -> Int32
    func commit(crc32: UInt32) -> Int32
}
