import Testing
@testable import SMKCore

private final class FakeMemory: WbWordMemory {
    var words: [UInt: UInt32] = [:]
    func load(_ address: UInt) -> UInt32 { words[address] ?? 0xDEAD_BEEF }
    func store(_ value: UInt32, _ address: UInt) { words[address] = value }
}

private final class FakePort: WbSystemPort {
    var clock: UInt32
    var response: (opcode: UInt16, status: UInt8)?
    var answerOnPoll = 0
    var polls = 0
    var postCount = 0
    var postedOpcode: UInt16 = 0
    var postedPayload: [UInt8] = []

    init(start: UInt32 = 0) { clock = start }

    func post(opcode: UInt16, payload: UnsafeRawBufferPointer) {
        postCount += 1
        polls = 0
        postedOpcode = opcode
        postedPayload = Array(payload)
    }

    func takeResponse() -> (opcode: UInt16, status: UInt8)? {
        polls += 1
        clock &+= 1
        // A guard so a broken timeout fails the test instead of hanging it.
        if polls > 10_000 { return (0, 0xEE) }
        return polls >= answerOnPoll && answerOnPoll > 0 ? response : nil
    }

    func nowMs() -> UInt32 { clock }
}

private func send(_ client: inout WbSystemClient<FakePort>, _ opcode: UInt16) -> UInt8 {
    let payload: [UInt8] = [1]
    return payload.withUnsafeBytes { client.send(opcode: opcode, payload: $0) }
}

private func removeAll(_ q: WbQueue<FakeMemory>) -> [UInt] {
    var out: [UInt] = []
    while let n = q.removeHead() { out.append(n) }
    return out
}

@Test func emptyQueueAfterReset() {
    let q = WbQueue(memory: FakeMemory(), head: 0x1000)
    q.reset()
    #expect(q.isEmpty)
    #expect(q.removeHead() == nil)
}

@Test func queueUsesSheetNodeLayout() {
    let mem = FakeMemory()
    let q = WbQueue(memory: mem, head: 0x1000)
    q.reset()
    #expect(mem.words[0x1000] == 0x1000)  // next
    #expect(mem.words[0x1004] == 0x1000)  // prev
    q.insertTail(0x2000)
    q.insertTail(0x3000)
    #expect(mem.words[0x1000] == 0x2000)
    #expect(mem.words[0x1004] == 0x3000)
    #expect(mem.words[0x2000] == 0x3000)
    #expect(mem.words[0x2004] == 0x1000)
    #expect(mem.words[0x3000] == 0x1000)
    #expect(mem.words[0x3004] == 0x2000)
}

@Test func queueKeepsOrderUnderInterleavedInsertAndRemove() {
    let q = WbQueue(memory: FakeMemory(), head: 0x1000)
    q.reset()
    q.insertTail(0x2000)
    q.insertTail(0x3000)
    #expect(q.removeHead() == 0x2000)
    q.insertTail(0x4000)
    #expect(q.removeHead() == 0x3000)
    #expect(q.removeHead() == 0x4000)
    #expect(q.removeHead() == nil)
    #expect(q.isEmpty)
}

@Test func spliceMovesAllNodesInOrder() {
    let mem = FakeMemory()
    let src = WbQueue(memory: mem, head: 0x1000)
    let dst = WbQueue(memory: mem, head: 0x1100)
    src.reset()
    dst.reset()
    dst.insertTail(0x5000)
    src.insertTail(0x2000)
    src.insertTail(0x3000)
    src.insertTail(0x4000)
    src.spliceAll(into: dst)
    #expect(src.isEmpty)
    #expect(removeAll(dst) == [0x5000, 0x2000, 0x3000, 0x4000])
    src.spliceAll(into: dst)  // splicing an empty queue does nothing
    #expect(dst.isEmpty)
}

private func boundedPair(_ nodes: [UInt]) -> (FakeMemory, WbQueue<FakeMemory>, WbQueue<FakeMemory>) {
    let mem = FakeMemory()
    let src = WbQueue(memory: mem, head: 0x1000)
    let dst = WbQueue(memory: mem, head: 0x1100)
    src.reset()
    dst.reset()
    for node in nodes { src.insertTail(node) }
    return (mem, src, dst)
}

@Test func boundedSpliceMovesUpToTheLimit() {
    let (_, src, dst) = boundedPair([0x2000, 0x3000])
    #expect(src.splice(into: dst, limit: 2) { _ in true })
    #expect(src.isEmpty)
    #expect(removeAll(dst) == [0x2000, 0x3000])
}

@Test func boundedSpliceLeavesNodesPastTheLimit() {
    let (_, src, dst) = boundedPair([0x2000, 0x3000, 0x4000])
    #expect(!src.splice(into: dst, limit: 2) { _ in true })
    #expect(removeAll(dst) == [0x2000, 0x3000])
    #expect(removeAll(src) == [0x4000])
}

@Test func boundedSpliceStopsAtABadNode() {
    let (_, src, dst) = boundedPair([0x2000, 0x3000, 0x4000])
    // 0x3000 is bad, so 0x2000 (whose next it is) stays too: unlinking it
    // would leave the head pointing at the bad address.
    #expect(!src.splice(into: dst, limit: 16) { $0 != 0x3000 })
    #expect(dst.isEmpty)
}

@Test func boundedSpliceNeverWritesThroughGarbage() {
    let (mem, src, dst) = boundedPair([0x2000, 0x3000])
    mem.store(0x9999_0000, 0x3000)  // corrupt next of the second node
    #expect(!src.splice(into: dst, limit: 16) { $0 < 0x8000 })
    #expect(removeAll(dst) == [0x2000])
    #expect(mem.words[0x9999_0000] == nil)
    #expect(mem.words[0x9999_0004] == nil)
}

private let bufferMap = WbBufferMap(
    pool: 0x2000, poolSize: 0x100, bleSpare: 0x3000, systemSpare: 0x3200,
    bleCommand: 0x4000, commandStatus: 0x4200)

@Test func onlyPoolAndSpareBuffersAreReleasable() {
    for node: UInt in [0x2000, 0x20F8, 0x3000, 0x3200] {
        #expect(bufferMap.isReleasable(node))
        #expect(bufferMap.isBleNode(node))
    }
    // Command and command status buffers are BLE nodes but never released.
    for node: UInt in [0x4000, 0x4200] {
        #expect(!bufferMap.isReleasable(node))
        #expect(bufferMap.isBleNode(node))
    }
    // Outside, past the pool, no room for a header, misaligned.
    for node: UInt in [0, 0x1FFC, 0x2100, 0x20FC, 0x2002, 0x3004] {
        #expect(!bufferMap.isReleasable(node))
        #expect(!bufferMap.isBleNode(node))
    }
}

@Test func sendReturnsResponseStatus() {
    let port = FakePort()
    port.answerOnPoll = 3
    port.response = (0xFC66, 0x00)
    var client = WbSystemClient(port: port)
    #expect(send(&client, 0xFC66) == 0x00)
    #expect(port.polls == 3)
    #expect(port.postedOpcode == 0xFC66)
    #expect(port.postedPayload == [1])
    #expect(!client.isUnresponsive)
    port.response = (0xFC69, 0x0C)
    #expect(send(&client, 0xFC69) == 0x0C)
    #expect(!client.isUnresponsive)
}

@Test func timeoutLatchesAndBlocksLaterCommands() {
    let port = FakePort()
    var client = WbSystemClient(port: port)
    #expect(send(&client, 0xFC69) == 0xFF)
    #expect(client.isUnresponsive)
    #expect(port.clock == 2000)
    // A late answer changes nothing: no second post.
    port.answerOnPoll = 1
    port.response = (0xFC69, 0x00)
    #expect(send(&client, 0xFC73) == 0xFF)
    #expect(port.postCount == 1)
}

@Test func timeoutIsWrapSafe() {
    let port = FakePort(start: 0xFFFF_FF00)
    var client = WbSystemClient(port: port)
    #expect(send(&client, 0xFC66) == 0xFF)
    #expect(port.polls == 2000)
    #expect(client.isUnresponsive)
}

@Test func bootStaysWaitingWithoutReady() {
    var boot = WbBootSequencer()
    #expect(boot.state == .reset)
    #expect(!boot.cpu2Ready)
    boot.started()
    #expect(boot.state == .waitingForReady)
    #expect(!boot.cpu2Ready)
    boot.bleInitFinished(status: 0)  // no Ready yet: ignored
    #expect(boot.state == .waitingForReady)
    #expect(!boot.cpu2Ready)
}

@Test func bootReachesReady() {
    var boot = WbBootSequencer()
    boot.started()
    boot.readyEventSeen()
    #expect(boot.state == .bleInitPending)
    #expect(boot.cpu2Ready)
    boot.bleInitFinished(status: 0x00)
    #expect(boot.state == .ready)
    #expect(boot.cpu2Ready)
    boot.readyEventSeen()  // a second Ready does not restart BLE_Init
    #expect(boot.state == .ready)
}

@Test func bootRejectedBleInitKeepsCpu2Ready() {
    var boot = WbBootSequencer()
    boot.started()
    boot.readyEventSeen()
    boot.bleInitFinished(status: 0x01)
    #expect(boot.state == .bleFailed)
    #expect(boot.cpu2Ready)
}
