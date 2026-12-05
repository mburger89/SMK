@testable import SMKCore

/// Test-only NOR flash. Erase sets 0xFF; program must land on erased units
/// (or, only when `allowsZeroRewrite` is set, write all-zero bytes: the
/// bond-bank delete); anything else is
/// recorded as a violation. Counts erases/programs per unit, records
/// program order, and injects faults. A "reboot" is a new store over the
/// same fake.
final class NorFlashFake: FlashBackend {
    struct Geometry: Sendable, CustomStringConvertible {
        let programUnit: Int
        let eraseUnit: Int
        let size: Int
        var description: String { "pu\(programUnit)/eu\(eraseUnit)" }
    }

    static let geometries: [Geometry] = [
        Geometry(programUnit: 4, eraseUnit: 4096, size: 4096),    // nRF
        Geometry(programUnit: 8, eraseUnit: 4096, size: 4096),    // WB
        Geometry(programUnit: 4, eraseUnit: 16384, size: 16384),  // F4
        Geometry(programUnit: 64, eraseUnit: 256, size: 4096),    // SAMD21
        Geometry(programUnit: 256, eraseUnit: 4096, size: 4096),  // RP2040 / RP2350
    ]

    var bytes: [UInt8]
    let size: Int
    let eraseUnit: Int
    let programUnit: Int

    // Observation.
    private(set) var eraseCalls: [(offset: Int, length: Int)] = []
    private(set) var programCalls: [(offset: Int, count: Int)] = []
    private(set) var violations: [String] = []
    private(set) var unitErases: [Int]
    private(set) var opCount = 0

    // Fault injection. Every op with index >= failFromOp fails (power loss);
    // the op with index == tearOp writes a prefix of tearBytes bytes first.
    var failFromOp: Int = .max
    var tearOp: Int = -1
    var tearBytes: Int = 0
    var flipBitOnProgramOp: Int = -1
    var flipBitIndex: Int = 0
    /// BTstack's alignment-4 TLV delete rewrites a programmed unit with zeros.
    /// Off by default so the keymap tests still flag any rewrite.
    var allowsZeroRewrite = false
    /// Models a backend whose blank-reading cells may be under-erased (nRF).
    var eraseEvenIfBlank = false
    /// A torn erase leaves the whole range reading 0xFF but under-erased
    /// (nRF partial erase); programming onto such a unit is a violation until
    /// a later erase completes it.
    var interruptedEraseReadsBlank = false
    private(set) var underErased: Set<Int> = []

    init(_ g: Geometry) {
        size = g.size; eraseUnit = g.eraseUnit; programUnit = g.programUnit
        bytes = [UInt8](repeating: 0xFF, count: g.size)
        unitErases = [Int](repeating: 0, count: g.size / g.eraseUnit)
    }

    var erases: Int { eraseCalls.count }
    var programs: Int { programCalls.count }

    func failAfterOps(_ n: Int) { failFromOp = n }
    func tearAt(_ op: Int, bytes n: Int) { tearOp = op; tearBytes = n; failFromOp = op + 1 }
    func clearFaults() { failFromOp = .max; tearOp = -1; flipBitOnProgramOp = -1 }

    func withContents<R>(_ body: (Span<UInt8>) -> R) -> R {
        bytes.withUnsafeBufferPointer { body($0.span) }
    }

    func erase(offset: Int, length: Int) -> Bool {
        let op = opCount; opCount += 1
        eraseCalls.append((offset, length))
        if offset < 0 || length <= 0 || offset + length > size || offset % eraseUnit != 0 || length % eraseUnit != 0 {
            violations.append("bad erase \(offset)+\(length)")
            return false
        }
        if op >= failFromOp && op != tearOp { return false }
        if op == tearOp && interruptedEraseReadsBlank {
            for i in 0..<length { bytes[offset + i] = 0xFF }
            for u in offset / eraseUnit ..< (offset + length) / eraseUnit { underErased.insert(u) }
            return false
        }
        let n = op == tearOp ? min(tearBytes, length) : length
        for i in 0..<n { bytes[offset + i] = 0xFF }
        if op == tearOp { return false }
        for u in offset / eraseUnit ..< (offset + length) / eraseUnit { underErased.remove(u) }
        for u in offset / eraseUnit ..< (offset + length) / eraseUnit { unitErases[u] += 1 }
        return true
    }

    func program(offset: Int, _ data: Span<UInt8>) -> Bool {
        let op = opCount; opCount += 1
        programCalls.append((offset, data.count))
        if offset < 0 || data.count <= 0 || offset + data.count > size
            || offset % programUnit != 0 || data.count % programUnit != 0 {
            violations.append("bad program \(offset)+\(data.count)")
            return false
        }
        if op >= failFromOp && op != tearOp { return false }
        let n = op == tearOp ? min(tearBytes, data.count) : data.count
        if underErased.contains(offset / eraseUnit) { violations.append("program onto under-erased unit at \(offset)") }
        // NOR rule, per program unit.
        var u = 0
        while u < data.count {
            var allZero = true
            for k in 0..<programUnit where data[u + k] != 0 { allZero = false }
            var erased = true
            for k in 0..<programUnit where bytes[offset + u + k] != 0xFF { erased = false }
            if !erased && !(allowsZeroRewrite && allZero) { violations.append("program onto non-erased unit at \(offset + u)") }
            u += programUnit
        }
        for i in 0..<n { bytes[offset + i] = data[i] }
        if op == flipBitOnProgramOp && n > 0 { bytes[offset + flipBitIndex % n] ^= 0x01 }
        return op == tearOp ? false : true
    }
}
