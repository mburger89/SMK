@testable import SMKCore

final class FakeKeymapStorage: KeymapStorage {
    var begun: [UInt16] = []
    var chunks: [(UInt16, [UInt8])] = []
    var commits: [UInt32] = []
    var erased = 0

    var beginResult: Int32 = 0
    var chunkResult: Int32 = 0
    var commitResult: Int32 = 0

    func load(into buffer: inout MutableSpan<UInt8>) -> Int? { nil }

    func erase() { erased += 1 }

    func beginWrite(totalLength: UInt16) -> Int32 {
        begun.append(totalLength)
        return beginResult
    }

    func writeChunk(offset: UInt16, _ data: Span<UInt8>) -> Int32 {
        var bytes: [UInt8] = []
        for i in 0..<data.count { bytes.append(data[i]) }
        chunks.append((offset, bytes))
        return chunkResult
    }

    func commit(crc32: UInt32) -> Int32 {
        commits.append(crc32)
        return commitResult
    }
}
