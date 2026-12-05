// Misc platform glue for the STM32F4 build: logging, the cooperative delay
// shim, the C entry point, board/connection-mode config, BLE HID stubs (out
// of scope this pass), the newlib syscall stub bodies, and the
// Embedded-Swift linker stubs.
//
// This is a build-only pass — no hardware exists for this board yet. kb_log
// below is a placeholder, same status as
// ports/nrf52840/platform/platform_glue.c's:
//   - kb_log: no-op. Real firmware should route this to a UART once one is
//     selected during hardware bring-up.
//   - pacing is no longer here: smk_scan_idle in ports/common/ScanIdle.swift
//     (SysTick clock), with smk_platform_poll below as its service pass.
//
// posix_memalign/_init are needed even for the Task 1 smoke test, not just
// the full app: Swift's Embedded runtime (swift_allocObject/
// swift_slowAlloc) unconditionally references posix_memalign, and
// startup_stm32f411xe.s's Reset_Handler unconditionally calls
// __libc_init_array (which calls _init) before main() — found empirically
// via real link errors during this port's Task 1, not anticipated by the
// plan. _init would normally come from crti.o/crtn.o, but CMakeLists.txt's
// -nostartfiles excludes those, so a trivial no-op stub is needed here
// instead. The rest of newlib's syscall stubs (_exit/_sbrk/_write/_read/
// etc.) are satisfied by CMakeLists.txt's --specs=nosys.specs link flag.

#include <stdint.h>

extern void smk_clock_init(void); // RCC/PLL bring-up (Task 2, ports/stm32f4/ClockInit.swift)
extern void smk_systick_start(void); // SysTick 1 ms clock (ports/common/SysTickClock.swift)
extern uint32_t smk_stack_guard_seed(void); // Swift: ports/stm32f4/StackGuardSeed.swift
extern uintptr_t __stack_chk_guard; // newlib-nano's .bss canary word (see ports/common/StackGuard.swift)
extern void app_main_swift(void); // shared entry point (Sources/smk/Main.swift)
extern void kb_usb_task(void);    // pumps TinyUSB (Task 5, ports/stm32f4/UsbHid.swift)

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
}

// --- Connection-mode config ------------------------------------------------
// This board always has real native-USB wired HID, no BLE, no wired-HID
// bridge — matching RP2040/nRF52840's pattern for boards without one.
int smk_has_wired_bridge(void) { return 1; }
int smk_default_mode_is_wired(void) { return 1; }

// --- Entry point -----------------------------------------------------------
int main(void) {
    smk_clock_init(); // RCC/PLL bring-up before anything else (Task 2)
    // Seed the stack-protector canary. The Swift entropy reader is an ordinary
    // call that has returned before the store, so no protected frame is live
    // across the write; this main() is plain C (no -fstack-protector).
    __stack_chk_guard = (uintptr_t)smk_stack_guard_seed();
    smk_systick_start(); // real clock for the scan pacer; needs the final CPU clock
    app_main_swift();  // never returns (infinite scan loop)
    return 0;
}

// posix_memalign and the Embedded-Swift Unicode linker stubs moved to the
// shared ports/common/embedded_swift_glue.c (identical across all ARM ports).

// --- _init (crti.o/crtn.o normally provide this; excluded by -nostartfiles) ---
void _init(void) {}
