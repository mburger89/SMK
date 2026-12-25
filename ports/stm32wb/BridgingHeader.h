// Bridging header for the STM32WB build of SMK (NUCLEO-WB55RG,
// STM32WB55RGVx).
//
// The shared Swift sources (Sources/smk/{Main,KeyMatrix}.swift,
// Sources/SMKCore/*.swift) need:
//   - libc   (strcmp / strncmp / atoi used by LayerEngine)
//
// GPIO matrix init (init_keyboard_pins) and USB HID (init_wired_link/
// send_wired_report) are both implemented directly in Swift here
// (ports/stm32wb/GPIOInit.swift, ports/stm32wb/UsbHid.swift, same module),
// so neither is declared below — same reasoning as ports/stm32f4's own
// bridging header. This board has no RGB chain and no wired-HID bridge, so
// neither of those externs appears here either.
//
// BLE HID is Swift too (ports/stm32wb/BleHidWb.swift over the IPCC mailbox to
// CPU2, ports/common/BleHidGatt.swift).

#pragma once

#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <stdlib.h>

// --- Platform glue implemented in ports/stm32wb/platform/platform_glue.c ---

// This board has real native-USB wired HID (Task 5, TinyUSB fsdev) and real
// BLE HID (Task 7); wired is the boot default, same as ports/nrf52840 and
// ports/rp2040.
int smk_has_wired_bridge(void);
int smk_default_mode_is_wired(void);

// Logging + cooperative delay (platform_glue.c)
void kb_log(const char *msg);
void smk_platform_poll(void); // one cooperative service pass per scan (USB, and BLE where present); pacing is smk_scan_idle() in Swift

// BLE HID: ports/common/BleHidGatt.swift's makeBleTransport() calls
// init_ble_hid(), defined in BleHidWb.swift. platform_glue.c keeps a stub for
// it under #ifndef SMK_HAS_REAL_BLE_HID_WB, which CMakeLists.txt compiles out.
void init_ble_hid(void);

// The runtime keymap store (ports/stm32wb/FlashBackend.swift) is Swift, so no C
// prototypes here.
