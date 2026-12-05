// nRF52840 USB HID glue — Swift port of ports/rp2040/platform/usb_hid.c's
// three functions (@_extern(c, ...) calls into TinyUSB's tud_* API, same
// shape Sources/smk/GPIOInit.swift already uses for ESP-IDF's driver
// functions). The "wired" half of the SMK contract.
//
// NOTE on symbol choice: this task's brief called for declaring
// tusb_init/tud_task/tud_hid_ready/tud_hid_keyboard_report directly, mirroring
// the *names* used in ports/rp2040/platform/usb_hid.c. That works fine in a
// C file (it's just calling into headers), but doesn't work from Swift: in
// the vendored ~/tinyusb checkout, `tusb_init` is a variadic **macro**
// (tusb.h) and `tud_task`/`tud_hid_ready`/`tud_hid_keyboard_report` are all
// `static inline` C functions (device/usbd.h, class/hid/hid_device.h) — none
// of those has a real, externally-linkable symbol for `@_extern(c, ...)` to
// bind to; a Swift build declaring them that way fails at link time with
// undefined references. Each has been swapped 1:1 for the real exported
// function it forwards to (verified in the vendored source):
//   tusb_init()                                -> tusb_rhport_init(0, nil)
//   tud_task()                                  -> tud_task_ext(.max, false)
//   tud_hid_ready()                             -> tud_hid_n_ready(0)
//   tud_hid_keyboard_report(id, mod, keycodes)  -> tud_hid_n_keyboard_report(0, id, mod, keycodes)
// Behavior is unchanged — these are exactly what the inline/macro forms
// expand to for a single-port, single-HID-instance-0 device (this board's
// setup, per tusb_config.h's CFG_TUSB_RHPORT0_MODE / CFG_TUD_HID).

@_extern(c, "tusb_rhport_init")
func tusb_rhport_init(_ rhport: UInt8, _ rhInit: UnsafeRawPointer?) -> Bool

@_extern(c, "tud_task_ext")
func tud_task_ext(_ timeoutMs: UInt32, _ inIsr: Bool)

@_extern(c, "tud_hid_n_ready")
func tud_hid_n_ready(_ instance: UInt8) -> Bool

@_extern(c, "tud_hid_n_keyboard_report")
func tud_hid_n_keyboard_report(_ instance: UInt8, _ reportID: UInt8, _ modifier: UInt8, _ keycode: UnsafePointer<UInt8>) -> Bool

// Implemented in platform/usb_descriptors.c (a C function) — this crosses
// the Swift/C boundary, so (unlike a same-module Swift-to-Swift call)
// needs @_extern(c, ...), matching this file's own tud_* declarations.
@_extern(c, "smk_keymap_usb_service")
func smk_keymap_usb_service()

// USBD interrupt forwarding (final review fix round, Critical #1). Without
// this, USBD_IRQHandler in the vector table (gcc_startup_nrf52840.S) falls
// through to the weak Default_Handler (`b .`, an infinite loop) — and
// dcd_int_enable() (~/tinyusb/src/portable/nordic/nrf5x/dcd_nrf5x.c),
// called from tusb_rhport_init() below via dcd_init(), unconditionally
// arms NVIC_EnableIRQ(USBD_IRQn) at boot. So the very first USBD event
// (VBUS/bus reset/endpoint activity) after init_wired_link() runs would
// vector straight into that infinite loop, hanging the whole firmware
// (scan loop, USB, and BLE together, since they all run from the same
// cooperative main loop). `tusb_int_handler` is TinyUSB's real exported
// ISR body (~/tinyusb/src/tusb.c) — signature `void tusb_int_handler(uint8_t
// rhport, bool in_isr)` verified directly against tusb.h/tusb.c during this
// fix — it's what feeds the event queue tud_task_ext() drains, so without
// this forward USB could never enumerate correctly even setting the hang
// aside. Same shape as MpslGlue.swift's RADIO_IRQHandler/RTC0_IRQHandler/
// TIMER0_IRQHandler forwarders (Task 5 fix round, same class of bug) and
// TinyUSB's own reference nRF BSP (~/tinyusb/hw/bsp/nrf/family.c's
// `void USBD_IRQHandler(void) { tusb_int_handler(0, true); }`).
@_extern(c, "tusb_int_handler")
func tusb_int_handler(_ rhport: UInt8, _ inIsr: Bool)

@c
func USBD_IRQHandler() {
    tusb_int_handler(0, true)
}

func init_wired_link() {
    // rhport 0, nil rh_init: same "backward compatible tusb_init(void)" path
    // the tusb_init() macro takes, defaulting to device role/full-speed per
    // CFG_TUSB_RHPORT0_MODE (tusb_config.h).
    _ = tusb_rhport_init(0, nil)
}

// Pump TinyUSB. Must be called frequently from the main loop; the
// smk_platform_poll in platform_glue.c (a C file) calls this every scan
// tick via its own `extern void kb_usb_task(void);` declaration — that
// crosses the Swift/C boundary for real (unlike init_wired_link/
// send_wired_report below, called only from Main.swift, plain Swift-to-
// Swift same-module resolution), so this one needs @c.
@c
func kb_usb_task() {
    tud_task_ext(UInt32.max, false) // wait-forever, not-in-ISR: same as tud_task()
    smk_keymap_usb_service()
}

// Send a standard 8-byte boot-keyboard report: [modifier][reserved][6 keys].
/// `false` when the IN endpoint is busy or TinyUSB refused the report; the
/// scan loop then offers the then-current report again on the next scan
/// instead of recording it as sent.
func send_wired_report(_ modifier: UInt8, _ keys: UnsafePointer<UInt8>) -> Bool {
    guard tud_hid_n_ready(0) else { return false }
    return tud_hid_n_keyboard_report(0, 0, modifier, keys)
}

// TinyUSB's own weak default for this symbol (src/tusb.c) only exists when
// CFG_TUSB_OS != OPT_OS_NONE; tusb_config.h sets OPT_OS_NONE here (no RTOS),
// so — per tusb.c's own comment ("tusb_time_millis_api() must be implemented
// by user application") — TinyUSB requires the app to supply it, or the
// link fails outright with an undefined reference (discovered empirically:
// tusb_time_delay_ms_api's OPT_OS_NONE fallback body, compiled unconditionally
// into tusb.c, references it). Crosses the Swift/C boundary for real (called
// from TinyUSB's C sources), hence @c.
//
// (Historical: this used to be an UNCALIBRATED per-call counter), NOT a real millisecond clock — no hardware timer is
// wired up yet (Task 5's MPSL/RTC init claims that peripheral). It's only
// enough to guarantee any bounded `while (tusb_time_millis_api() - t0 < ms)`
// wait TinyUSB does internally terminates, not that it takes the right
// amount of real time; needs a real tick source before hardware bring-up.
// A real millisecond clock now: the shared SysTick clock
// (ports/common/SysTickClock.swift, started from main()).
@c
func tusb_time_millis_api() -> UInt32 {
    smk_now_ms()
}

struct UsbHidTransport: HIDTransport {
    func send(_ report: borrowing HIDReport) -> Bool {
        let modifier = report.modifier
        return report.withKeyBytes { send_wired_report(modifier, $0) }
    }
}

func makeWiredTransport() -> (any HIDTransport)? {
    init_wired_link()
    return UsbHidTransport()
}
