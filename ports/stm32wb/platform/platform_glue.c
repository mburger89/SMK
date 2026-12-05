// Misc platform glue for the STM32WB build: logging, the cooperative delay
// shim, the C entry point, board/connection-mode config, the (now
// compiled-out) BLE HID stubs, the newlib syscall stub bodies, and the
// Embedded-Swift linker stubs.
//
// This is a build-only pass — no hardware bring-up beyond Tasks 1-3 has
// happened yet. kb_log below is a placeholder, same status
// as ports/stm32f4/platform/platform_glue.c's:
//   - kb_log: no-op. Real firmware should route this to a UART once one is
//     selected during hardware bring-up.
//   - pacing is no longer here: smk_platform_poll below only pumps USB/BLE;
//     the scan period is ports/common/ScanIdle.swift on the SysTick clock.
//
// posix_memalign/_init are needed even for the Task 1 smoke test, not just
// the full app — see this file's own Task 1 version for the full story
// (same real finding as STM32F4's Task 1). Carried forward unchanged here.

#include <stdint.h>

extern void smk_clock_init(void); // RCC/HSE/HSI48/CRS bring-up (Task 2, ports/stm32wb/ClockInit.swift)
extern void smk_systick_start(void); // SysTick 1 ms clock (ports/common/SysTickClock.swift)
extern uint32_t smk_stack_guard_seed(void); // Swift: ports/stm32wb/StackGuardSeed.swift
extern uintptr_t __stack_chk_guard; // newlib-nano's .bss canary word (see ports/common/StackGuard.swift)
extern void app_main_swift(void); // shared entry point (Sources/smk/Main.swift)
extern void kb_usb_task(void);    // pumps TinyUSB (Task 5, ports/stm32wb/UsbHid.swift)

#ifdef SMK_HAS_REAL_BLE_HID_WB
// Task 7 (platform/ble_hid_wb.c): one call per scan tick drives BTstack's
// embedded run loop, which in turn polls the IPCC transport data source
// (SHCI system events, the CPU2-ready -> SHCI_C2_BLE_Init transition, and
// HCI event/ACL delivery into BTstack). Same cooperative-polling pattern as
// ports/nrf52840/platform/platform_glue.c's sdc_transport_poll() +
// btstack_run_loop_embedded_execute_once() pair.
extern void smk_ble_poll(void);
extern void smk_bond_maintain(void); // idle-time spare bond-bank erase (ports/common/BtstackFlashBank.swift)
#endif

// --- Logging -----------------------------------------------------------
void kb_log(const char *msg) {
    (void)msg;
}

// --- Cooperative poll ------------------------------------------------------
// Called once per scan by smk_scan_idle() (ports/common/ScanIdle.swift), which
// then spins until the real 1 ms scan period (SysTick clock,
// ports/common/SysTickClock.swift) has elapsed. This used to be vTaskDelay(),
// an uncalibrated busy loop; pacing now lives in the Swift pacer. Only the
// cooperative service calls remain here.
void smk_platform_poll(void) {
    kb_usb_task();
#ifdef SMK_HAS_REAL_BLE_HID_WB
    smk_ble_poll();
    smk_bond_maintain();
#endif
}

// --- Connection-mode config ------------------------------------------------
// This board has real native-USB wired HID (Task 5) and now real BLE HID too
// (Task 7, platform/ble_hid_wb.c). Wired stays the boot default, matching
// ports/nrf52840/ and ports/rp2040/ — `toggle_conn` switches to BLE at
// runtime.
int smk_has_wired_bridge(void) { return 1; }
int smk_default_mode_is_wired(void) { return 1; }

// --- BLE HID stub (superseded by platform/ble_hid_wb.c since Task 7) -------
// Sources/smk/Main.swift calls these unconditionally regardless of board.
// ports/stm32wb/CMakeLists.txt defines SMK_HAS_REAL_BLE_HID_WB for the whole
// target now that ble_hid_wb.c provides the real definitions, so this block
// compiles out — without the guard both files would define the same
// C-linkage symbols and the link would fail with a multiple-definition
// error. Same mechanism as ports/nrf52840/platform/platform_glue.c's
// SMK_HAS_REAL_BLE_HID_SDC. Kept (rather than deleted) so the port still
// builds if BLE is ever configured out.
#ifndef SMK_HAS_REAL_BLE_HID_WB
void init_ble_hid(void) {
    // Stub — Task 7 (ble_hid_wb.c) provides the real implementation.
}

void send_keyboard_report(uint8_t modifier, uint8_t *keycodes) {
    (void)modifier;
    (void)keycodes;
}
#endif

// --- Entry point -----------------------------------------------------------
int main(void) {
    smk_clock_init(); // RCC/HSE/HSI48/CRS bring-up before anything else (Task 2)
    // Seed the stack-protector canary. The Swift entropy reader (needs HSI48 from smk_clock_init) is an ordinary
    // call that has returned before the store, so no protected frame is live
    // across the write; this main() is plain C (no -fstack-protector).
    __stack_chk_guard = (uintptr_t)smk_stack_guard_seed();
    smk_systick_start(); // real clock for the scan pacer and BTstack; needs the final CPU clock
    app_main_swift();  // never returns (infinite scan loop)
    return 0;
}

// posix_memalign and the Embedded-Swift Unicode linker stubs moved to the
// shared ports/common/embedded_swift_glue.c (identical across all ARM ports).

// --- _init (crti.o/crtn.o normally provide this; excluded by -nostartfiles) ---
void _init(void) {}
