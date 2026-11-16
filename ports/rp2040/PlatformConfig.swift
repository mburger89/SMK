// RP2040 board/connection-mode config and logging — Swift port of the
// portable half of ports/rp2040/platform/platform_glue.c. main(),
// posix_memalign, and the Unicode-stdlib linker stubs stay in
// platform_glue.c — see that file's own comments and this plan's design
// spec for why (real C-runtime entry point / Swift-runtime bootstrap
// shims with genuine bootstrapping-order risk if moved).

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@_extern(c, "printf")
func printf(_ format: UnsafePointer<CChar>, _ arg: UnsafePointer<CChar>) -> Int32

func kb_log(_ msg: UnsafePointer<CChar>) {
    _ = printf("[SMK] %s\n", msg)
}

// RP2040 always has real native-USB wired HID (UsbHid.swift/TinyUSB), so
// it's always available and stays the boot default, unchanged from before
// this option existed.
func smk_has_wired_bridge() -> Int32 { 1 }
func smk_default_mode_is_wired() -> Int32 { 1 }

// No @_extern for kb_usb_task: Task 2 already ported it to Swift
// (ports/rp2040/UsbHid.swift, `@c func kb_usb_task` — kept @c there
// for a reason specific to when Task 2 landed, but that doesn't stop this
// same-module call from working). Declaring @_extern(c, "kb_usb_task")
// here as well would be a same-module redeclaration conflict, not a
// harmless duplicate — see this project's established SourceKit lesson
// on exactly this mistake (feedback/CLAUDE.md history: same-module
// Swift-to-Swift calls need neither @_extern nor @c).

// ble_kbd_uart_poll: Task 13 ported smk_kbd_rp2040's BLE UART transport to
// Swift (ports/rp2040/BleHidKbdUart.swift, same module as this file) — no
// @_extern permitted here anymore, that would be a same-module
// redeclaration conflict (same established SourceKit lesson as
// kb_usb_task above).

// Used by BleHidKbdUart.swift's bring-up delays (not by the scan loop any more).
@_extern(c, "sleep_ms")
func sleep_ms(_ ms: UInt32)

// Real microsecond clock for the shared scan pacer (ports/common/ScanIdle.swift):
// time_us_64() is an out-of-line pico-sdk function reading the 1 MHz timer.
@_extern(c, "time_us_64")
func time_us_64() -> UInt64

@c
func smk_now_us() -> UInt32 { UInt32(truncatingIfNeeded: time_us_64()) }

@c
func smk_now_ms() -> UInt32 { UInt32(truncatingIfNeeded: time_us_64() / 1000) }

// One cooperative service pass per scan, called by smk_scan_idle(). Not
// declared in BridgingHeader.h: a same-module definition cannot coexist with
// an imported prototype.
@c
func smk_platform_poll() {
    kb_usb_task()
    #if SMK_BOARD_KBD_RP2040
    ble_kbd_uart_poll()
    #endif
}
