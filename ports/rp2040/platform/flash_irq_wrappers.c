// Wrapper functions for pico-sdk hardware_sync static-inline functions,
// plus the keymap sector offset — all needed by ports/rp2040/FlashBackend.swift via
// @_extern(c, ...).
//
// save_and_disable_interrupts()/restore_interrupts() (hardware/sync.h) are
// __force_inline static, meaning they're not exported symbols when the
// header is only #include'd from a non-inlining Swift translation unit —
// same situation gpio_init_wrappers.c documents for hardware/gpio.h. These
// wrappers provide real, non-inline entry points for the same
// functionality.
//
// The keymap sector offset depends on the board-specific PICO_FLASH_SIZE_BYTES
// macro (not visible to Swift), so it is exported as a function too.

#include "pico/stdlib.h"
#include "hardware/sync.h"
#include "hardware/flash.h"
#include "smk_flash_layout.h"

uint32_t smk_save_and_disable_interrupts(void) {
    return save_and_disable_interrupts();
}

void smk_restore_interrupts(uint32_t status) {
    restore_interrupts(status);
}

// Flash offset of the keymap sector: last sector, or the one before it on
// RP2350 A2-supported builds (see smk_flash_layout.h).
uint32_t smk_keymap_store_offset(void) {
    return SMK_KEYMAP_STORE_OFFSET;
}
