// BLE HID transport bring-up for the STM32WB: BTstack is the HCI host, CPU2
// (ST's HCI Layer wireless firmware) the controller, reached through
// WbMailbox.swift / WbShci.swift. The HID-over-GATT half is the shared
// ports/common/BleHidGatt.swift. Written from
// docs/superpowers/notes/stm32wb-mailbox-facts.md ("sheet" below), not derived
// from ST code; the shape follows ports/nrf52840/BleHidSdc.swift.
//
// Everything here runs in main context: smk_ble_poll() takes what the IPCC
// interrupts queued and hands it to BTstack, outside any BTstack callback, so
// no btstack_data_source_t is needed.
//
// *** Build-only, never run on hardware. ***

// --- BTstack core ------------------------------------------------------------

@_extern(c, "btstack_memory_init")
func btstack_memory_init()

@_extern(c, "btstack_run_loop_embedded_get_instance")
func btstack_run_loop_embedded_get_instance() -> UnsafeMutableRawPointer?

@_extern(c, "btstack_run_loop_init")
func btstack_run_loop_init(_ runLoop: UnsafeMutableRawPointer?)

@_extern(c, "btstack_run_loop_embedded_execute_once")
func btstack_run_loop_embedded_execute_once()

@_extern(c, "hci_init")
func hci_init(_ transport: UnsafeRawPointer?, _ transportConfig: UnsafeRawPointer?)

// hci_transport_t (btstack/src/hci_transport.h): name pointer + 9 function
// pointers in declaration order, the same mirror as BleHidSdc.swift's.
struct HciTransportVtable {
    var name: UnsafePointer<CChar>?
    var initFn: (@convention(c) (UnsafeRawPointer?) -> Void)?
    var open: (@convention(c) () -> Int32)?
    var close: (@convention(c) () -> Int32)?
    var registerPacketHandler: (@convention(c) ((@convention(c) (UInt8, UnsafeMutablePointer<UInt8>?, UInt16) -> Void)?) -> Void)?
    // Non-nil: BTstack treats this transport as asynchronous and keeps its
    // packet buffer until HCI_EVENT_TRANSPORT_PACKET_SENT.
    var canSendPacketNow: (@convention(c) (UInt8) -> Int32)?
    var sendPacket: (@convention(c) (UInt8, UnsafeMutablePointer<UInt8>?, Int32) -> Int32)?
    var setBaudrate: UnsafeRawPointer? = nil
    var resetLink: UnsafeRawPointer? = nil
    var setScoConfig: UnsafeRawPointer? = nil
}

// --- State (main context only) ----------------------------------------------

// HCI packet types (Bluetooth Core Spec Vol 4 Part A) and the BTstack events a
// transport emits (btstack_defines.h).
private let hciCommandDataPacket: UInt8 = 0x01
private let hciAclDataPacket: UInt8 = 0x02
private let hciEventPacket: UInt8 = 0x04
private let hciEventHardwareError: UInt8 = 0x10
private let hciEventTransportReady: UInt8 = 0x6D
private let hciEventTransportPacketSent: UInt8 = 0x6E

nonisolated(unsafe) private var wbPacketHandler: (@convention(c) (UInt8, UnsafeMutablePointer<UInt8>?, UInt16) -> Void)? = nil
nonisolated(unsafe) private var wbBoot = WbBootSequencer()
/// A command or ACL packet is with CPU2 and BTstack has not been told it was
/// sent.
nonisolated(unsafe) private var wbCommandSentPending = false
nonisolated(unsafe) private var wbAclSentPending = false

/// True once CPU2 has reported Ready (FlashBackend.swift).
func smk_wb_cpu2_ready() -> Int32 {
    wbBoot.cpu2Ready ? 1 : 0
}

// --- Events made here --------------------------------------------------------

private func wbEmit<let count: Int>(_ event: InlineArray<count, UInt8>) {
    var event = event
    withUnsafeMutableBytes(of: &event) { bytes in
        wbPacketHandler?(hciEventPacket, bytes.baseAddress!.assumingMemoryBound(to: UInt8.self), UInt16(bytes.count))
    }
}

private func wbEmitHardwareError() {
    let event: InlineArray<3, UInt8> = [hciEventHardwareError, 1, 0x01]
    wbEmit(event)
}

private func wbEmitPacketSent() {
    let event: InlineArray<2, UInt8> = [hciEventTransportPacketSent, 0]
    wbEmit(event)
}

private func wbEmitTransportReady() {
    let event: InlineArray<2, UInt8> = [hciEventTransportReady, 0]
    wbEmit(event)
}

// --- hci_transport_t ---------------------------------------------------------

// Called by BTstack on power-on, so CPU2 stays in reset until then. The order
// inside is the sheet's (section 10, O11 and O12).
//
// Boots once. BTstack calls this again when it power-cycles after a hardware
// error; CPU2 is still running then, owns the shared tables and pool, and sends
// no second Ready, so nothing here may be touched.
private func wbTransportInit(_ transportConfig: UnsafeRawPointer?) {
    guard wbBoot.state == .reset else { return }
    WbMailbox.resetChannels()
    WbMailbox.initTables()
    wbBoot.started()
    WbMailbox.startCpu2()
}

private func wbTransportOpen() -> Int32 { 0 }
private func wbTransportClose() -> Int32 { 0 }

private func wbTransportRegisterPacketHandler(_ handler: (@convention(c) (UInt8, UnsafeMutablePointer<UInt8>?, UInt16) -> Void)?) {
    wbPacketHandler = handler
}

// Nothing may be sent before BLE_Init has succeeded: BTstack asks right after
// power-on, and HCI_EVENT_TRANSPORT_READY is what makes it ask again.
private func wbTransportCanSendPacketNow(_ packetType: UInt8) -> Int32 {
    if wbBoot.state != .ready { return 0 }
    switch packetType {
    case hciCommandDataPacket: return WbMailbox.bleCommandBufferFree() ? 1 : 0
    case hciAclDataPacket: return WbMailbox.aclCanSend ? 1 : 0
    default: return 1
    }
}

private func wbTransportSendPacket(_ packetType: UInt8, _ packet: UnsafeMutablePointer<UInt8>?, _ size: Int32) -> Int32 {
    guard let packet, size >= 0 else { return -1 }
    let source = UnsafeRawBufferPointer(start: packet, count: Int(size))
    switch packetType {
    case hciCommandDataPacket:
        // Not every command waits for HCI flow control credit
        // (Host_Number_Of_Completed_Packets does not), so the buffer is only
        // written once CPU2 has taken the previous one and no response can be
        // waiting in it.
        guard WbMailbox.bleCommandBufferFree() else { return -1 }
        let buffer = WbMailbox.bleCommandBuffer
        guard source.count <= buffer.count else { return -1 }
        buffer.copyMemory(from: source)
        WbMailbox.sendBleCommand()
        // smk_ble_poll() reports it sent once CPU2 has taken it: BTstack then
        // cannot build the next command before the channel is free.
        wbCommandSentPending = true
        return 0
    case hciAclDataPacket:
        guard WbMailbox.aclCanSend else { return -1 }
        let buffer = WbMailbox.aclBuffer
        guard source.count <= buffer.count else { return -1 }
        buffer.copyMemory(from: source)
        WbMailbox.sendAcl()
        // smk_ble_poll() reports it sent once CPU2 has acknowledged.
        wbAclSentPending = true
        return 0
    default:
        break
    }
    wbEmitHardwareError()
    return -1
}

nonisolated(unsafe) private var wbTransport = HciTransportVtable(
    name: nil, // permanent copy installed by init_ble_hid (see below)
    initFn: wbTransportInit,
    open: wbTransportOpen,
    close: wbTransportClose,
    registerPacketHandler: wbTransportRegisterPacketHandler,
    canSendPacketNow: wbTransportCanSendPacketNow,
    sendPacket: wbTransportSendPacket
)

// --- Poll --------------------------------------------------------------------

// BTstack gets a copy, never the mailbox buffer: a command response lies in
// the command buffer, and a handler running before the others (SM) can send the
// next command over it. The bytes in front are BTstack's
// HCI_INCOMING_PRE_BUFFER_SIZE (6 without Classic).
// The copy is on the stack: delivery runs only from smk_ble_poll, never nested.
private let wbPreBufferSize = 6

/// Hands one queued BLE event or ACL packet to BTstack. The length sent on is
/// the packet's own. ACL data is limited to 251 bytes (sheet section 10,
/// Buffers). An event's one length byte cannot exceed the fixed 258-byte serial
/// view, so wbEventFits rejects nothing here; neither check knows the size of
/// the buffer CPU2 put the packet in.
private func wbDeliver(_ serial: UnsafeRawBufferPointer) {
    var type: UInt8 = 0
    var length = 0 // bytes after the type byte; 0 = not deliverable
    switch serial[0] {
    case WbPacketType.bleEvent:
        // Event code, payload length, payload.
        if wbEventFits(serial) {
            type = hciEventPacket
            length = Int(serial[2]) + 2
        }
    case WbPacketType.aclData:
        // Handle (2), data length (2), data.
        let dataLength = Int(serial[3]) | Int(serial[4]) << 8
        if dataLength <= WbLayout.maxAclDataLength {
            type = hciAclDataPacket
            length = dataLength + 4
        }
    default:
        break
    }
    guard length > 0 else {
        wbEmitHardwareError()
        return
    }
    var packetCopy = InlineArray<264, UInt8>(repeating: 0) // 6 + 258
    withUnsafeMutableBytes(of: &packetCopy) { copy in
        let body = UnsafeMutableRawBufferPointer(rebasing: copy[wbPreBufferSize ..< wbPreBufferSize + length])
        body.copyMemory(from: UnsafeRawBufferPointer(rebasing: serial[1 ..< 1 + length]))
        wbPacketHandler?(type, body.baseAddress!.assumingMemoryBound(to: UInt8.self), UInt16(length))
    }
}

private func wbTransportStep() {
    while let packet = WbMailbox.takeSystemEvent() {
        if wbIsReadyEvent(WbMailbox.serialBytes(of: packet)) { wbBoot.readyEventSeen() }
        if !WbMailbox.releaseEvent(packet) { break }
    }

    if wbBoot.state == .bleInitPending {
        wbBoot.bleInitFinished(status: WbShci.bleInit())
        // Rejected or unanswered: BTstack never hears "ready", so BLE stays
        // off while USB and the scan loop keep running.
        if wbBoot.state == .ready { wbEmitTransportReady() }
    }

    if wbAclSentPending && WbMailbox.aclCanSend {
        wbAclSentPending = false // first: the handler may send the next one
        wbEmitPacketSent()
    }

    while let packet = WbMailbox.takeBleEvent() {
        wbDeliver(WbMailbox.serialBytes(of: packet))
        if !WbMailbox.releaseEvent(packet) { break }
    }

    // After the events: the next command may overwrite a response among them.
    if wbCommandSentPending && WbMailbox.bleCommandBufferFree() {
        wbCommandSentPending = false // first: the handler may send the next one
        wbEmitPacketSent()
    }

    if WbMailbox.takeQueueFault() { wbEmitHardwareError() }
}

/// Called once per scan from platform_glue.c's smk_platform_poll.
@c
func smk_ble_poll() {
    // The mailbox queues are not set up before the transport's init.
    if wbBoot.state != .reset { wbTransportStep() }
    btstack_run_loop_embedded_execute_once()
}

// --- BTstack HAL (hal_time_ms.h / hal_cpu.h) ---------------------------------

@c
func hal_time_ms() -> UInt32 { smk_now_ms() }

@c
func hal_cpu_disable_irqs() { _ = smk_irq_disable_save() }

@c
func hal_cpu_enable_irqs() { smk_irq_restore(0) }

/// Does not sleep: the scan loop busy-polls (see the SysTick clock note in
/// CLAUDE.md).
@c
func hal_cpu_enable_irqs_and_sleep() { smk_irq_restore(0) }

// --- Bring-up ----------------------------------------------------------------

@c(init_ble_hid)
func initBleHidWb() {
    // CPU2's radio clocks, before anything can release CPU2.
    smk_enable_lse_and_rf_wakeup_clock()

    // BTstack's memory pools are empty until this runs.
    btstack_memory_init()

    // Must precede hci_init(), which registers timers with the run loop.
    btstack_run_loop_init(btstack_run_loop_embedded_get_instance())

    // Before sm_init, so le_device_db finds the TLV. CPU2 is still in reset.
    smk_bond_storage_init()

    // "stm32wb-ipcc" + NUL. BTstack keeps the pointer: a permanent copy.
    let name: InlineArray<13, UInt8> = [0x73, 0x74, 0x6D, 0x33, 0x32, 0x77, 0x62, 0x2D, 0x69, 0x70, 0x63, 0x63, 0x00]
    let nameStorage = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: name.count)
    for i in name.indices { nameStorage[i] = name[i] }
    wbTransport.name = UnsafeRawPointer(nameStorage.baseAddress!).assumingMemoryBound(to: CChar.self)

    withUnsafePointer(to: &wbTransport) { hci_init(UnsafeRawPointer($0), nil) }

    // GATT/SM/advertising setup + hci_power_control(HCI_POWER_ON), which runs
    // wbTransportInit above.
    smk_ble_hid_gatt_setup()
}
