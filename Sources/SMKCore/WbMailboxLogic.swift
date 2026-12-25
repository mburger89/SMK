// STM32WB CPU1/CPU2 mailbox: shared-memory queue, system command client and
// CPU2 boot sequencer. Pure logic over injected memory and port, host-tested.
// Source of every fact: docs/superpowers/notes/stm32wb-mailbox-facts.md
// (section numbers below; sections 10 and 11 override earlier ones). Written
// from those facts, not derived from ST code.

/// 32-bit access to the memory holding a queue. The hardware conformer must
/// use volatile accesses, since CPU2 changes the same words.
protocol WbWordMemory {
    func load(_ address: UInt) -> UInt32
    func store(_ value: UInt32, _ address: UInt)
}

/// A circular doubly linked list in shared memory (section 3). Head and nodes
/// share one header: `next` at offset 0, `prev` at offset 4. No interrupt
/// masking here: callers mask where the queue is shared with an interrupt.
struct WbQueue<M: WbWordMemory> {
    let memory: M
    let head: UInt

    init(memory: M, head: UInt) {
        self.memory = memory
        self.head = head
    }

    private func next(_ node: UInt) -> UInt {
        UInt(memory.load(node &+ UInt(WbLayout.queueNodeNextOffset)))
    }

    private func prev(_ node: UInt) -> UInt {
        UInt(memory.load(node &+ UInt(WbLayout.queueNodePrevOffset)))
    }

    private func setNext(_ node: UInt, _ value: UInt) {
        memory.store(UInt32(truncatingIfNeeded: value), node &+ UInt(WbLayout.queueNodeNextOffset))
    }

    private func setPrev(_ node: UInt, _ value: UInt) {
        memory.store(UInt32(truncatingIfNeeded: value), node &+ UInt(WbLayout.queueNodePrevOffset))
    }

    func reset() {
        setNext(head, head)
        setPrev(head, head)
    }

    var isEmpty: Bool { next(head) == head }

    func insertTail(_ node: UInt) {
        let tail = prev(head)
        setPrev(node, tail)
        setNext(node, head)
        setNext(tail, node)
        setPrev(head, node)
    }

    func removeHead() -> UInt? {
        let node = next(head)
        if node == head { return nil }
        let after = next(node)
        let before = prev(node)
        setPrev(after, before)
        setNext(before, after)
        return node
    }

    /// Moves every node, in order, to the tail of `other`.
    func spliceAll(into other: WbQueue<M>) {
        while let node = removeHead() {
            other.insertTail(node)
        }
    }

    /// spliceAll for a queue CPU2 writes: moves at most `limit` nodes and
    /// follows no address `isValid` rejects. False if nodes were left behind,
    /// because of either.
    func splice(into other: WbQueue<M>, limit: Int, isValid: (UInt) -> Bool) -> Bool {
        var moved = 0
        while true {
            let node = next(head)
            if node == head { return true }
            if moved == limit || !isValid(node) { return false }
            let after = next(node)
            guard after == head || isValid(after) else { return false }
            setPrev(after, head)
            setNext(head, after)
            other.insertTail(node)
            moved &+= 1
        }
    }
}

/// The buffers a queue node from CPU2 may be in, by address (sheet section 10,
/// Buffers).
struct WbBufferMap {
    let pool: UInt
    let poolSize: UInt
    let bleSpare: UInt
    let systemSpare: UInt
    let bleCommand: UInt
    let commandStatus: UInt

    /// Pool and spare buffers: the ones given back to CPU2's memory manager.
    /// A pool node is 4-byte aligned with room for its 8-byte header.
    func isReleasable(_ node: UInt) -> Bool {
        if node == bleSpare || node == systemSpare { return true }
        return node & 3 == 0 && node &- pool <= poolSize &- UInt(WbLayout.queueNodeSize)
    }

    /// A BLE event may also lie in the command or command status buffer.
    func isBleNode(_ node: UInt) -> Bool {
        node == bleCommand || node == commandStatus || isReleasable(node)
    }
}

/// The system channel as the command client sees it.
protocol WbSystemPort {
    /// Hands a command to CPU2.
    mutating func post(opcode: UInt16, payload: UnsafeRawBufferPointer)
    /// The response to the posted command, once CPU2 has written it.
    mutating func takeResponse() -> (opcode: UInt16, status: UInt8)?
    /// Millisecond clock; may wrap.
    func nowMs() -> UInt32
}

/// Sends one system command at a time (section 7) and waits for its response.
/// A command that is not answered in time latches CPU2 as unresponsive for
/// good: its late answer would be taken for the next command's.
struct WbSystemClient<P: WbSystemPort> {
    static var timeoutMs: UInt32 { 2000 }
    static var noResponseStatus: UInt8 { 0xFF }

    var port: P
    private(set) var isUnresponsive = false

    init(port: P) {
        self.port = port
    }

    /// The response status, or 0xFF on timeout and on every call after one.
    mutating func send(opcode: UInt16, payload: UnsafeRawBufferPointer) -> UInt8 {
        if isUnresponsive { return Self.noResponseStatus }
        port.post(opcode: opcode, payload: payload)
        return waitForResponse()
    }

    /// The poll loop, kept out of line so the build gate can check it survives.
    @inline(never)
    mutating func waitForResponse() -> UInt8 {
        let start = port.nowMs()
        while true {
            if let response = port.takeResponse() { return response.status }
            if port.nowMs() &- start >= Self.timeoutMs {
                isUnresponsive = true
                return Self.noResponseStatus
            }
        }
    }
}

/// CPU2's boot progress (section 6): start, Ready event, then BLE_Init.
struct WbBootSequencer {
    enum State {
        case reset, waitingForReady, bleInitPending, ready, bleFailed
    }

    private(set) var state = State.reset

    /// True once CPU2 has reported Ready: it then answers the flash-sharing
    /// protocol, even if BLE_Init is rejected.
    var cpu2Ready: Bool {
        switch state {
        case .reset, .waitingForReady: return false
        case .bleInitPending, .ready, .bleFailed: return true
        }
    }

    mutating func started() {
        if state == .reset { state = .waitingForReady }
    }

    mutating func readyEventSeen() {
        if state == .waitingForReady { state = .bleInitPending }
    }

    mutating func bleInitFinished(status: UInt8) {
        if state == .bleInitPending { state = status == 0 ? .ready : .bleFailed }
    }
}
