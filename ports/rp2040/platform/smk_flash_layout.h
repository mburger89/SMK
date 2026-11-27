// Flash layout shared by the RP2040-family keymap store and BLE bond banks.
//
// Top of flash, high to low:
//   RP2040 family:  [bond bank 0 4K][bond bank 1 4K][keymap 4K]            <- end
//   RP2350 + A2:    [bond bank 0 4K][bond bank 1 4K][keymap 4K][spare 4K]  <- end
//
// The spare last sector exists because RP2350 A2's bootrom needs the UF2
// "absolute block" workaround for erratum RP2350-E10: a drag-and-drop UF2
// built with picotool --abs-block (pico-sdk's default while
// PICO_RP2350_A2_SUPPORTED is 1, the default) starts with a block at
// 0x10ffff00 that wraps to the last sector of a smaller flash, and the
// bootrom erases that sector. pico-sdk's own pico_btstack_flash_bank keeps
// the same sector free for the same reason. The condition below is the
// same one btstack_flash_bank.h uses.
#pragma once

#include "pico.h"
#include "hardware/flash.h"

#if PICO_RP2350 && PICO_RP2350_A2_SUPPORTED
#define SMK_FLASH_SPARE_TAIL_BYTES FLASH_SECTOR_SIZE
#else
#define SMK_FLASH_SPARE_TAIL_BYTES 0
#endif

// Flash offset of the 4 KB runtime keymap sector.
#define SMK_KEYMAP_STORE_OFFSET \
    (PICO_FLASH_SIZE_BYTES - SMK_FLASH_SPARE_TAIL_BYTES - FLASH_SECTOR_SIZE)
