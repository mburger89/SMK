// Misc platform glue for the RP2040 build: the C entry point. Logging, the
// cooperative delay shim, and connection-mode config were ported to Swift —
// see ports/rp2040/PlatformConfig.swift; posix_memalign and the
// Embedded-Swift linker stubs live in the shared
// ports/common/embedded_swift_glue.c.
//
// Counterpart to the relevant bits of Sources/components/kb_main.c (ESP32).

#include "pico/stdlib.h"

#include <stdint.h>

extern void app_main_swift(void); // shared entry point (Sources/smk/Main.swift)
extern uint32_t smk_stack_guard_seed(void); // Swift: ports/rp2040/StackGuardSeed.swift
// newlib-nano's canary word (.bss). Its __stack_chk_init constructor runs from
// .init_array and sets it to the constant 0xFF0A0000; replaced below.
extern uintptr_t __stack_chk_guard;

// --- Entry point -----------------------------------------------------------
int main(void) {
    // Seed the stack-protector canary first: main is plain C (no protected
    // frame live across the store), and nothing from Swift has run yet.
    __stack_chk_guard = (uintptr_t)smk_stack_guard_seed();
    stdio_init_all();
    app_main_swift(); // never returns (infinite scan loop)
    return 0;
}

// posix_memalign and the Embedded-Swift Unicode linker stubs moved to the
// shared ports/common/embedded_swift_glue.c (identical across all ARM ports).
