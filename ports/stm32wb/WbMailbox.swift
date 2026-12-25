// STM32WB CPU1/CPU2 mailbox: IPCC, shared memory, both IPCC interrupts.
// Source of every value: docs/superpowers/notes/stm32wb-mailbox-facts.md
// ("sheet" below; its sections 10 and 11 override earlier ones) and RM0434.
// Written from those facts, not derived from ST code. The packet codec, the
// queue and the command client are host-tested in Sources/SMKCore/WbMailbox*.
//
// Barriers: smk_dmb() before every CHnS/CHnC write and after every flag read
// that hands a buffer to this core. It is an opaque C call, so it also stops
// the compiler moving the plain buffer accesses across it.

// cortex_m_intrinsics.c. The PRIMASK pair is the port's only declaration of it
// (also used by FlashBackend.swift and BleHidWb.swift).
@_extern(c, "smk_irq_disable_save") func smk_irq_disable_save() -> UInt32
@_extern(c, "smk_irq_restore") func smk_irq_restore(_ primask: UInt32)
@_extern(c, "smk_cpu_sev") private func wbSev()
@_extern(c, "smk_cpu_wfe") private func wbWfe()
@_extern(c, "smk_dmb") private func wbDmb()

// MARK: - Registers

/// One whole 32-bit word (IPCC, EXTI, NVIC and shared memory: word access).
@Register(bitWidth: 32)
struct WbWord32 {
    @ReadWrite(bits: 0..<32, as: UInt32.self) var value: VALUE
}

// IPCC, base 0x58000C00 (sheet section 5; RM0434 section 9.4).
// C1CR: RXOIE bit 0, TXFIE bit 16. C1MR: CHnOM bit n-1, CHnFM bit n+15
// (1 = masked). C1SCR (write only): CHnC bit n-1 clears a CPU2-to-CPU1 flag,
// CHnS bit n+15 sets a CPU1-to-CPU2 flag. C1TOC2SR / C2TOC1SR: CHnF bit n-1
// (1 = occupied). C2MR / C2SCR are CPU2's mirrors of C1MR / C1SCR.
@RegisterBlock
struct WbIpccBlock {
    @RegisterBlock(offset: 0x00) var c1cr: Register<WbWord32>
    @RegisterBlock(offset: 0x04) var c1mr: Register<WbWord32>
    @RegisterBlock(offset: 0x08) var c1scr: Register<WbWord32>
    @RegisterBlock(offset: 0x0C) var c1toc2sr: Register<WbWord32>
    @RegisterBlock(offset: 0x14) var c2mr: Register<WbWord32>
    @RegisterBlock(offset: 0x18) var c2scr: Register<WbWord32>
    @RegisterBlock(offset: 0x1C) var c2toc1sr: Register<WbWord32>
}
private let ipcc = WbIpccBlock(unsafeAddress: 0x5800_0C00)

// EXTI, base 0x58000800 (sheet sections 6 and 10 O11; RM0434 section 16.6).
// Line 41 (CPU1 SEV to CPU2) is bit 9 of RTSR2 and of C2EMR2.
@RegisterBlock
struct WbExtiBlock {
    @RegisterBlock(offset: 0x20) var rtsr2: Register<WbWord32>
    @RegisterBlock(offset: 0xD4) var c2emr2: Register<WbWord32>
}
private let exti = WbExtiBlock(unsafeAddress: 0x5800_0800)
private let extiLine41: UInt32 = 1 << 9

// NVIC ISER1 (ISER0 at 0xE000E100, one bit per IRQ, write 1 to enable).
// IPCC_C1_RX is IRQ 44, IPCC_C1_TX IRQ 45 (sheet section 5): bits 12 and 13.
@RegisterBlock
struct WbNvicBlock {
    @RegisterBlock(offset: 0x04) var iser1: Register<WbWord32>
}
private let nvic = WbNvicBlock(unsafeAddress: 0xE000_E100)
private let nvicIpccBits: UInt32 = 1 << (44 - 32) | 1 << (45 - 32)

// Channel numbers (sheet section 5, "Channels and interrupts").
private let chBle: UInt32 = 1 // BLE command out, BLE event in
private let chSystem: UInt32 = 2 // system command/response out, system event in
private let chRelease: UInt32 = 4 // buffer release out (traces in: left masked)
private let chAcl: UInt32 = 6 // ACL data out

/// Hardware semaphore guarding CLK48/HSI48 (AN5289 sections 4.3 and 5.2).
private let hsemSemClk48: UInt32 = 5

/// CHnOM / CHnC / CHnF of channel `n`.
@inline(__always) private func rxBit(_ n: UInt32) -> UInt32 { 1 << (n - 1) }
/// CHnFM / CHnS of channel `n`.
@inline(__always) private func txBit(_ n: UInt32) -> UInt32 { 1 << (n + 15) }

private let allChannels: UInt32 = 0x3F
private let allMasked: UInt32 = 0x003F_003F

/// Clears C1MR mask bits. Thread code calls this with interrupts masked.
@inline(__always) private func unmask(_ bits: UInt32) {
    let old = ipcc.c1mr.read().value
    ipcc.c1mr.write { $0.value = old & ~bits }
}

/// Sets C1MR mask bits. Thread code calls this with interrupts masked.
@inline(__always) private func mask(_ bits: UInt32) {
    let old = ipcc.c1mr.read().value
    ipcc.c1mr.write { $0.value = old | bits }
}

/// Raises the CPU1-to-CPU2 flag of channel `n`.
@inline(__always) private func setFlag(_ n: UInt32) {
    wbDmb()
    ipcc.c1scr.write { $0.value = txBit(n) }
}

/// True while CPU2 has not yet taken what CPU1 put on channel `n`.
@inline(__always) private func isBusy(_ n: UInt32) -> Bool {
    ipcc.c1toc2sr.read().value & rxBit(n) != 0
}

// MARK: - Shared memory

/// Volatile 32-bit access at a runtime address.
struct WbVolatileMemory: WbWordMemory {
    func load(_ address: UInt) -> UInt32 {
        Register<WbWord32>(unsafeAddress: address).read().value
    }

    func store(_ value: UInt32, _ address: UInt) {
        Register<WbWord32>(unsafeAddress: address).write { $0.value = value }
    }
}

private let shared = WbVolatileMemory()

// The linker script places these three sections in SRAM2a, NOLOAD (sheet
// sections 1 and 10): no initial value can be relied on, so initTables()
// writes every word. @section needs a literal, hence the spelled-out zeros;
// wbClear() checks each size against WbLayout.

// Reference table: 40 bytes, alone in its section so it sits at the SRAM2a base.
// Not private: tools/build_all.sh looks its address up by name.
@section("MAPPING_TABLE")
nonisolated(unsafe) var wbRefTable: InlineArray<10, UInt32> = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

// Device info table, 64 bytes, written by CPU2.
@section("MB_MEM1")
nonisolated(unsafe) private var wbDeviceInfoTable: InlineArray<16, UInt32> = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
]

// BLE table, 16 bytes.
@section("MB_MEM1")
nonisolated(unsafe) private var wbBleTable: InlineArray<4, UInt32> = [0, 0, 0, 0]

// Thread table, 16 bytes, unused.
@section("MB_MEM1")
nonisolated(unsafe) private var wbThreadTable: InlineArray<4, UInt32> = [0, 0, 0, 0]

// System table, 8 bytes.
@section("MB_MEM1")
nonisolated(unsafe) private var wbSystemTable: InlineArray<2, UInt32> = [0, 0]

// Memory manager table, 28 bytes.
@section("MB_MEM1")
nonisolated(unsafe) private var wbMemoryManagerTable: InlineArray<7, UInt32> = [0, 0, 0, 0, 0, 0, 0]

// Traces table, 4 bytes.
@section("MB_MEM1")
nonisolated(unsafe) private var wbTracesTable: InlineArray<1, UInt32> = [0]

// MAC 802.15.4 table, 12 bytes, unused.
@section("MB_MEM1")
nonisolated(unsafe) private var wbMacTable: InlineArray<3, UInt32> = [0, 0, 0]

// Zigbee table, 12 bytes, unused.
@section("MB_MEM1")
nonisolated(unsafe) private var wbZigbeeTable: InlineArray<3, UInt32> = [0, 0, 0]

// LLD tests table, 8 bytes, unused.
@section("MB_MEM1")
nonisolated(unsafe) private var wbLldTestsTable: InlineArray<2, UInt32> = [0, 0]

// BLE LLD table, 8 bytes, unused.
@section("MB_MEM1")
nonisolated(unsafe) private var wbBleLldTable: InlineArray<2, UInt32> = [0, 0]

// BLE event queue head (CPU2 appends).
@section("MB_MEM1")
nonisolated(unsafe) private var wbBleEventQueue: InlineArray<2, UInt32> = [0, 0]

// System event queue head (CPU2 appends).
@section("MB_MEM1")
nonisolated(unsafe) private var wbSystemEventQueue: InlineArray<2, UInt32> = [0, 0]

// Free buffer queue head (CPU1 appends).
@section("MB_MEM1")
nonisolated(unsafe) private var wbFreeQueue: InlineArray<2, UInt32> = [0, 0]

// Traces queue head.
@section("MB_MEM1")
nonisolated(unsafe) private var wbTracesQueue: InlineArray<2, UInt32> = [0, 0]

// BLE command buffer, 267 bytes.
@section("MB_MEM1")
nonisolated(unsafe) private var wbBleCommand: InlineArray<67, UInt32> = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0,
]

// Command status buffer, 15 bytes.
@section("MB_MEM2")
nonisolated(unsafe) private var wbCommandStatus: InlineArray<4, UInt32> = [0, 0, 0, 0]

// Asynchronous event pool, 1340 bytes.
@section("MB_MEM2")
nonisolated(unsafe) private var wbEventPool: InlineArray<335, UInt32> = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
]

// System command/response buffer, 267 bytes.
@section("MB_MEM2")
nonisolated(unsafe) private var wbSystemCommand: InlineArray<67, UInt32> = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0,
]

// System spare event buffer, 266 bytes.
@section("MB_MEM2")
nonisolated(unsafe) private var wbSystemSpareEvent: InlineArray<67, UInt32> = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0,
]

// BLE spare event buffer, 266 bytes.
@section("MB_MEM2")
nonisolated(unsafe) private var wbBleSpareEvent: InlineArray<67, UInt32> = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0,
]

// HCI ACL data buffer, 264 bytes.
@section("MB_MEM2")
nonisolated(unsafe) private var wbAclData: InlineArray<66, UInt32> = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0,
]

// CPU1-only, ordinary RAM: three list heads (BLE events, system events,
// buffers waiting for release) and three flags, read and written through
// volatile accesses.
nonisolated(unsafe) private var wbLocalQueues: InlineArray<6, UInt32> = [0, 0, 0, 0, 0, 0]
nonisolated(unsafe) private var wbFlags: InlineArray<3, UInt32> = [0, 0, 0]

/// Opcode of the last system command posted (main context only).
nonisolated(unsafe) private var wbPostedOpcode: UInt16 = 0

@inline(__always) private func wbAddress<T>(_ storage: inout T) -> UInt {
    withUnsafeMutablePointer(to: &storage) { UInt(bitPattern: $0) }
}

/// Zeroes a shared object, which must hold at least `bytes`.
@inline(__always) private func wbClear<T>(_ storage: inout T, _ bytes: Int) {
    precondition(MemoryLayout<T>.size >= bytes)
    wbZero(wbAddress(&storage), MemoryLayout<T>.size)
}

/// One out-of-line loop for every object wbClear() is called on.
@inline(never) private func wbZero(_ base: UInt, _ size: Int) {
    var offset = 0
    while offset < size {
        shared.store(0, base &+ UInt(offset))
        offset &+= 4
    }
}

@inline(__always) private func wbPointer(_ address: UInt, _ offset: Int, _ value: UInt) {
    shared.store(UInt32(truncatingIfNeeded: value), address &+ UInt(offset))
}

@inline(__always) private func wbQueue(_ head: UInt) -> WbQueue<WbVolatileMemory> {
    WbQueue(memory: shared, head: head)
}

private var bleLocal: WbQueue<WbVolatileMemory> { wbQueue(wbAddress(&wbLocalQueues)) }
private var systemLocal: WbQueue<WbVolatileMemory> { wbQueue(wbAddress(&wbLocalQueues) &+ 8) }
private var releaseLocal: WbQueue<WbVolatileMemory> { wbQueue(wbAddress(&wbLocalQueues) &+ 16) }

/// Set by the TX interrupt once CPU2 has written the system response.
private var systemResponseReady: Register<WbWord32> {
    Register(unsafeAddress: wbAddress(&wbFlags))
}

/// Non-zero from sendAcl() until CPU2 acknowledges the packet.
private var aclPending: Register<WbWord32> {
    Register(unsafeAddress: wbAddress(&wbFlags) &+ 4)
}

/// A bad queue node was seen: 0 = none, 1 = to report, 2 = reported.
private var queueFault: Register<WbWord32> {
    Register(unsafeAddress: wbAddress(&wbFlags) &+ 8)
}

private func wbRecordFault() {
    if queueFault.read().value == 0 { queueFault.write { $0.value = 1 } }
}

/// WbBufferMap over the mailbox buffers, in one out-of-line copy: is `node` a
/// BLE queue node (`ble`), or a releasable buffer?
@inline(never) private func wbIsNode(_ node: UInt, ble: Bool) -> Bool {
    let buffers = WbBufferMap(
        pool: wbAddress(&wbEventPool), poolSize: UInt(WbLayout.eventPoolSize),
        bleSpare: wbAddress(&wbBleSpareEvent), systemSpare: wbAddress(&wbSystemSpareEvent),
        bleCommand: wbAddress(&wbBleCommand), commandStatus: wbAddress(&wbCommandStatus))
    return ble ? buffers.isBleNode(node) : buffers.isReleasable(node)
}

private func wbBuffer(_ address: UInt, _ count: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer(bitPattern: address), count: count)
}

/// Removes the head of a queue the RX interrupt appends to.
private func wbTake(_ queue: WbQueue<WbVolatileMemory>) -> UnsafeMutableRawPointer? {
    let primask = smk_irq_disable_save()
    let node = queue.removeHead()
    smk_irq_restore(primask)
    guard let node else { return nil }
    return UnsafeMutableRawPointer(bitPattern: node)
}

/// Gives the pending buffers back to CPU2 if it is not holding the free queue,
/// else waits for the channel's TX-free interrupt (sheet section 6, "Buffer
/// release"). Call with interrupts masked or from the TX interrupt.
private func wbFlushReleases() {
    if releaseLocal.isEmpty {
        mask(txBit(chRelease))
    } else if isBusy(chRelease) {
        unmask(txBit(chRelease))
    } else {
        mask(txBit(chRelease))
        wbDmb()
        releaseLocal.spliceAll(into: wbQueue(wbAddress(&wbFreeQueue)))
        setFlag(chRelease)
    }
}

// MARK: - Mailbox

enum WbMailbox {
    /// First step, before the tables: IPCC clock on, every flag cleared and
    /// every channel masked on both sides (sheet section 10, O12).
    static func resetChannels() {
        rcc.ahb3enr.modify { $0.ipccen = true }
        _ = rcc.ahb3enr.read()
        ipcc.c1scr.write { $0.value = allChannels }
        ipcc.c2scr.write { $0.value = allChannels }
        ipcc.c1mr.write { $0.value = allMasked }
        ipcc.c2mr.write { $0.value = allMasked }
    }

    /// Writes every shared word and sets up the reference table, the unused
    /// tables, the system channel and the traces (sheet sections 2 and 10).
    /// Call after resetChannels() and before startCpu2().
    static func initTables() {
        wbClear(&wbRefTable, WbLayout.refTableSize)
        wbClear(&wbDeviceInfoTable, WbLayout.deviceInfoTableSize)
        wbClear(&wbBleTable, WbLayout.bleTableSize)
        wbClear(&wbThreadTable, WbLayout.threadTableSize)
        wbClear(&wbSystemTable, WbLayout.systemTableSize)
        wbClear(&wbMemoryManagerTable, WbLayout.memoryManagerTableSize)
        wbClear(&wbTracesTable, WbLayout.tracesTableSize)
        wbClear(&wbMacTable, WbLayout.macTableSize)
        wbClear(&wbZigbeeTable, WbLayout.zigbeeTableSize)
        wbClear(&wbLldTestsTable, WbLayout.lldTestsTableSize)
        wbClear(&wbBleLldTable, WbLayout.bleLldTableSize)
        wbClear(&wbBleEventQueue, WbLayout.queueNodeSize)
        wbClear(&wbFreeQueue, WbLayout.queueNodeSize)
        wbClear(&wbBleCommand, WbLayout.commandBufferSize)
        wbClear(&wbCommandStatus, WbLayout.commandStatusBufferSize)
        wbClear(&wbEventPool, WbLayout.eventPoolSize)
        wbClear(&wbSystemCommand, WbLayout.systemCommandBufferSize)
        wbClear(&wbSystemSpareEvent, WbLayout.spareEventBufferSize)
        wbClear(&wbBleSpareEvent, WbLayout.spareEventBufferSize)
        wbClear(&wbAclData, WbLayout.aclBufferSize)

        bleLocal.reset()
        systemLocal.reset()
        releaseLocal.reset()
        systemResponseReady.write { $0.value = 0 }
        aclPending.write { $0.value = 0 }
        queueFault.write { $0.value = 0 }

        // All ten entries point at tables this side owns (section 10, O8).
        let ref = wbAddress(&wbRefTable)
        wbPointer(ref, WbLayout.refTableDeviceInfoOffset, wbAddress(&wbDeviceInfoTable))
        wbPointer(ref, WbLayout.refTableBleTableOffset, wbAddress(&wbBleTable))
        wbPointer(ref, WbLayout.refTableThreadTableOffset, wbAddress(&wbThreadTable))
        wbPointer(ref, WbLayout.refTableSystemTableOffset, wbAddress(&wbSystemTable))
        wbPointer(ref, WbLayout.refTableMemoryManagerTableOffset, wbAddress(&wbMemoryManagerTable))
        wbPointer(ref, WbLayout.refTableTracesTableOffset, wbAddress(&wbTracesTable))
        wbPointer(ref, WbLayout.refTableMacTableOffset, wbAddress(&wbMacTable))
        wbPointer(ref, WbLayout.refTableZigbeeTableOffset, wbAddress(&wbZigbeeTable))
        wbPointer(ref, WbLayout.refTableLldTestsTableOffset, wbAddress(&wbLldTestsTable))
        wbPointer(ref, WbLayout.refTableBleLldTableOffset, wbAddress(&wbBleLldTable))

        let system = wbAddress(&wbSystemTable)
        wbQueue(wbAddress(&wbSystemEventQueue)).reset()
        wbPointer(system, WbLayout.systemTableCommandBufferOffset, wbAddress(&wbSystemCommand))
        wbPointer(system, WbLayout.systemTableEventQueueOffset, wbAddress(&wbSystemEventQueue))

        // An empty traces queue and no traces pool (section 10, O7). Channel 4
        // RX stays masked, so trace events are never delivered.
        wbQueue(wbAddress(&wbTracesQueue)).reset()
        wbPointer(wbAddress(&wbTracesTable), WbLayout.tracesTableQueueOffset, wbAddress(&wbTracesQueue))
    }

    /// Enables the interrupts, sets up the memory manager, boots CPU2 and sets
    /// up the BLE channel, in the order of sheet section 10, O12 and O11. CPU2
    /// reports Ready later, as a system event.
    static func startCpu2() {
        ipcc.c1cr.write { $0.value = 1 << 0 | 1 << 16 } // RXOIE, TXFIE
        nvic.iser1.write { $0.value = nvicIpccBits }
        let primask = smk_irq_disable_save()
        unmask(rxBit(chSystem))
        smk_irq_restore(primask)

        let manager = wbAddress(&wbMemoryManagerTable)
        wbQueue(wbAddress(&wbFreeQueue)).reset()
        wbPointer(manager, WbLayout.memoryManagerTableBleSpareOffset, wbAddress(&wbBleSpareEvent))
        wbPointer(manager, WbLayout.memoryManagerTableSystemSpareOffset, wbAddress(&wbSystemSpareEvent))
        wbPointer(manager, WbLayout.memoryManagerTableEventPoolOffset, wbAddress(&wbEventPool))
        shared.store(UInt32(WbLayout.eventPoolSize), manager &+ UInt(WbLayout.memoryManagerTableEventPoolSizeOffset))
        wbPointer(manager, WbLayout.memoryManagerTableFreeQueueOffset, wbAddress(&wbFreeQueue))

        // USB runs from HSI48, which CPU2 switches off when it starts the
        // BLE stack unless CPU1 holds semaphore 5 (AN5289 sections 4.3 and
        // 5.2). Taken before CPU2 is released and never released. One attempt:
        // if CPU2 already runs and holds it, carry on.
        rcc.ahb3enr.modify { $0.hsemen = true }
        _ = rcc.ahb3enr.read()
        _ = smk_stm32wb_hsem_lock(hsemSemClk48, 0)

        // The boot step (section 10, O11): the tables must be in memory first.
        wbDmb()
        rcc.c2ahb3enr.modify { $0.ipccen = true }
        let rising = exti.rtsr2.read().value
        exti.rtsr2.write { $0.value = rising | extiLine41 }
        let events = exti.c2emr2.read().value
        exti.c2emr2.write { $0.value = events | extiLine41 }
        wbSev()
        wbWfe()
        pwr.cr4.modify { $0.c2boot = true }

        let ble = wbAddress(&wbBleTable)
        wbQueue(wbAddress(&wbBleEventQueue)).reset()
        wbPointer(ble, WbLayout.bleTableCommandBufferOffset, wbAddress(&wbBleCommand))
        wbPointer(ble, WbLayout.bleTableCommandStatusBufferOffset, wbAddress(&wbCommandStatus))
        wbPointer(ble, WbLayout.bleTableEventQueueOffset, wbAddress(&wbBleEventQueue))
        wbPointer(ble, WbLayout.bleTableAclDataBufferOffset, wbAddress(&wbAclData))
        wbDmb()
        let again = smk_irq_disable_save()
        unmask(rxBit(chBle))
        smk_irq_restore(again)
    }

    // MARK: HCI out

    /// Where the next HCI command goes: opcode, parameter length, parameters,
    /// without the packet type byte (258 bytes).
    static var bleCommandBuffer: UnsafeMutableRawBufferPointer {
        let offset = WbLayout.commandPacketOpcodeOffset
        return wbBuffer(wbAddress(&wbBleCommand) &+ UInt(offset), WbLayout.commandBufferSize - offset)
    }

    /// True once bleCommandBuffer may be written: CPU2 has taken the last
    /// command (CH1F = 0), and no BLE event is waiting, posted (C2TOC1 CH1F) or
    /// queued here, since a command response can lie in that buffer. Deviates
    /// from sheet section 10, O12 ("no wait"): HCI command credit does not cover
    /// every command (BTstack's HCI_Reset resend after an init timeout). The
    /// reads are in this order so that an event moved by the
    /// interrupt in between is not missed.
    static func bleCommandBufferFree() -> Bool {
        if isBusy(chBle) || ipcc.c2toc1sr.read().value & rxBit(chBle) != 0 { return false }
        wbDmb()
        return bleLocal.isEmpty
    }

    /// Sends the command in bleCommandBuffer. Call only while
    /// bleCommandBufferFree().
    static func sendBleCommand() {
        wbBuffer(wbAddress(&wbBleCommand), WbLayout.commandBufferSize)[WbLayout.packetTypeOffset] =
            WbPacketType.bleCommand
        setFlag(chBle)
    }

    /// Where the next ACL packet goes: handle and flags, data length, data,
    /// without the packet type byte (255 bytes). Write only while aclCanSend.
    static var aclBuffer: UnsafeMutableRawBufferPointer {
        let offset = WbLayout.aclPacketHandleOffset
        return wbBuffer(wbAddress(&wbAclData) &+ UInt(offset), WbLayout.aclBufferSize - offset)
    }

    /// Sends the packet in aclBuffer. The acknowledge is TX free on channel 6
    /// (sheet section 10, O10).
    static func sendAcl() {
        wbBuffer(wbAddress(&wbAclData), WbLayout.aclBufferSize)[WbLayout.packetTypeOffset] =
            WbPacketType.aclData
        let primask = smk_irq_disable_save()
        aclPending.write { $0.value = 1 }
        setFlag(chAcl)
        unmask(txBit(chAcl)) // after the flag: a free channel interrupts at once
        smk_irq_restore(primask)
    }

    /// False from sendAcl() until CPU2 has acknowledged the packet.
    @inline(__always) static var aclCanSend: Bool {
        if aclPending.read().value != 0 { return false }
        wbDmb()
        return true
    }

    /// True once after a queue node outside the mailbox buffers was seen.
    static func takeQueueFault() -> Bool {
        if queueFault.read().value != 1 { return false }
        queueFault.write { $0.value = 2 }
        return true
    }

    // MARK: Events in

    /// The oldest BLE event or ACL packet, as its list header address.
    static func takeBleEvent() -> UnsafeMutableRawPointer? {
        let packet = wbTake(bleLocal)
        wbDmb()
        return packet
    }

    /// The oldest system event, as its list header address.
    static func takeSystemEvent() -> UnsafeMutableRawPointer? {
        let packet = wbTake(systemLocal)
        wbDmb()
        return packet
    }

    /// A taken packet's bytes from the type byte on, as the Task 3 codec reads
    /// them. 258 bytes; the packet's own length field says how many count.
    static func serialBytes(of packet: UnsafeMutableRawPointer) -> UnsafeRawBufferPointer {
        UnsafeRawBufferPointer(
            start: packet + WbLayout.packetTypeOffset,
            count: WbLayout.eventPacketMaxSize - WbLayout.packetHeaderSize)
    }

    /// Gives a taken packet's buffer back to CPU2. Every taken packet comes
    /// here once. By address: the command and command status buffers are kept,
    /// pool and spare buffers go back. False for any other address, which is
    /// recorded as a fault and not released.
    @inline(never) static func releaseEvent(_ packet: UnsafeMutableRawPointer) -> Bool {
        let node = UInt(bitPattern: packet)
        guard wbIsNode(node, ble: false) else {
            if wbIsNode(node, ble: true) { return true }
            wbRecordFault()
            return false
        }
        let primask = smk_irq_disable_save()
        releaseLocal.insertTail(node)
        wbFlushReleases()
        smk_irq_restore(primask)
        return true
    }

    // MARK: System channel (used by WbHardwareSystemPort)

    fileprivate static func postSystemCommand(opcode: UInt16, payload: UnsafeRawBufferPointer) {
        let primask = smk_irq_disable_save()
        mask(txBit(chSystem))
        systemResponseReady.write { $0.value = 0 }
        smk_irq_restore(primask)
        wbPostedOpcode = opcode

        let buffer = wbBuffer(wbAddress(&wbSystemCommand), WbLayout.systemCommandBufferSize)
        // Refused: nothing is sent, and the response is a failure at once (a
        // time-out would latch CPU2 as unresponsive). The last response, at
        // either offset, is erased.
        guard payload.count <= WbLayout.maxParameterLength else {
            for i in 0 ..< 2 * WbLayout.packetHeaderSize { buffer[i] = 0 }
            systemResponseReady.write { $0.value = 1 }
            return
        }
        // Clear the last response at offset 0; the command overwrites offset 8.
        for i in 0..<WbLayout.packetHeaderSize { buffer[i] = 0 }
        buffer[WbLayout.packetTypeOffset] = WbPacketType.systemCommand
        buffer[WbLayout.commandPacketOpcodeOffset] = UInt8(truncatingIfNeeded: opcode)
        buffer[WbLayout.commandPacketOpcodeOffset + 1] = UInt8(truncatingIfNeeded: opcode >> 8)
        buffer[WbLayout.commandPacketLengthOffset] = UInt8(truncatingIfNeeded: payload.count)
        UnsafeMutableRawBufferPointer(rebasing: buffer[WbLayout.commandPacketParametersOffset...]).copyMemory(from: payload)

        let again = smk_irq_disable_save()
        setFlag(chSystem)
        unmask(txBit(chSystem)) // after the flag: a free channel interrupts at once
        smk_irq_restore(again)
    }

    /// nil until CPU2 has released the channel, then non-nil once per post.
    /// The response is looked for at offset 0, then at offset 8 (AN5289 does
    /// not give the offset), and must carry the posted opcode.
    /// An answer that does not parse is a failure (status 0xFF), not "not yet":
    /// CPU2 has answered, so no late answer can follow and the client must not
    /// latch.
    fileprivate static func takeSystemResponse() -> (opcode: UInt16, status: UInt8)? {
        guard systemResponseReady.read().value != 0 else { return nil }
        systemResponseReady.write { $0.value = 0 }
        wbDmb()
        let buffer = UnsafeRawBufferPointer(
            wbBuffer(wbAddress(&wbSystemCommand), WbLayout.systemCommandBufferSize))
        var offset = 0
        while offset <= WbLayout.packetHeaderSize {
            if let response = wbParseCommandComplete(UnsafeRawBufferPointer(rebasing: buffer[offset...])),
               response.opcode == wbPostedOpcode {
                return response
            }
            offset &+= WbLayout.packetHeaderSize
        }
        return (opcode: wbPostedOpcode, status: 0xFF)
    }
}

/// The system channel for WbSystemClient.
struct WbHardwareSystemPort: WbSystemPort {
    mutating func post(opcode: UInt16, payload: UnsafeRawBufferPointer) {
        WbMailbox.postSystemCommand(opcode: opcode, payload: payload)
    }

    mutating func takeResponse() -> (opcode: UInt16, status: UInt8)? {
        WbMailbox.takeSystemResponse()
    }

    func nowMs() -> UInt32 { smk_now_ms() }
}

// MARK: - Interrupts

/// Moves CPU2's queue to a local one, then clears the channel flag, which
/// hands the shared list back (sheet section 6, "Event intake"). At most 16
/// nodes, all in mailbox buffers: the rest stays and a fault is recorded.
private func wbDrain(_ head: UInt, into local: WbQueue<WbVolatileMemory>, channel: UInt32) {
    wbDmb()
    let ble = channel == chBle
    // There are only about ten distinct buffers, so more than 16 nodes means a
    // cycle.
    let complete = wbQueue(head).splice(into: local, limit: 16) { wbIsNode($0, ble: ble) }
    if !complete { wbRecordFault() }
    wbDmb()
    ipcc.c1scr.write { $0.value = rxBit(channel) }
}

/// One channel per entry, system before BLE (sheet section 10, O12). The other
/// channel, if also occupied, re-enters.
@c
func IPCC_C1_RX_IRQHandler() {
    let pending = ipcc.c2toc1sr.read().value & ~ipcc.c1mr.read().value
    if pending & rxBit(chSystem) != 0 {
        wbDrain(wbAddress(&wbSystemEventQueue), into: systemLocal, channel: chSystem)
    } else if pending & rxBit(chBle) != 0 {
        wbDrain(wbAddress(&wbBleEventQueue), into: bleLocal, channel: chBle)
    }
}

/// TX free: asserted while an unmasked channel is free, so each one is masked
/// here (sheet section 5; RM0434 section 9.3).
@c
func IPCC_C1_TX_IRQHandler() {
    let masked = ipcc.c1mr.read().value
    let busy = ipcc.c1toc2sr.read().value
    func isDone(_ channel: UInt32) -> Bool {
        masked & txBit(channel) == 0 && busy & rxBit(channel) == 0
    }
    if isDone(chSystem) {
        mask(txBit(chSystem))
        systemResponseReady.write { $0.value = 1 }
    }
    if isDone(chAcl) {
        mask(txBit(chAcl))
        aclPending.write { $0.value = 0 }
    }
    if isDone(chRelease) {
        wbFlushReleases()
    }
}
