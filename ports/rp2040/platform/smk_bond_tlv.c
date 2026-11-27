// RP2040-family BLE bond persistence glue.
//
// Bonds live in pico-sdk's pico_btstack_flash_bank (two 4 KB banks). The
// placement is set by ports/rp2040/CMakeLists.txt; this file checks it at
// compile time and, for smk_kbd_rp2040, starts the TLV.
//
// Pico W / Pico 2 W get their TLV from pico-sdk's btstack_cyw43_init() (called
// by cyw43_arch_init()), over the same pico_flash_bank_instance(); they only
// use the _Static_asserts below. smk_kbd_rp2040 has its own UART transport and
// calls smk_rp2040_bond_tlv_setup() from init_ble_hid() right after
// hci_init() and before smk_ble_hid_gatt_setup() (so before sm_init()).
//
// C because btstack_tlv_flash_bank_t (in ports/common/smk_btstack_tlv.c)
// depends on BTstack config macros; this file only forwards to it.

#include "pico/btstack_flash_bank.h"
#include "hardware/flash.h"
#include "smk_flash_layout.h"

// Layout: [bank0 4K][bank1 4K][keymap 4K] then, on RP2350 A2 builds only, one
// spare sector for erratum RP2350-E10 (smk_flash_layout.h). The keymap sector
// is SMK_KEYMAP_STORE_OFFSET (KeymapStoreFlash.swift).
_Static_assert(PICO_FLASH_BANK_TOTAL_SIZE == 2 * FLASH_SECTOR_SIZE,
               "bond banks must be two flash sectors");
_Static_assert(PICO_FLASH_BANK_STORAGE_OFFSET + PICO_FLASH_BANK_TOTAL_SIZE
                   == SMK_KEYMAP_STORE_OFFSET,
               "bond banks must end exactly where the keymap sector begins");
_Static_assert(PICO_FLASH_BANK_STORAGE_OFFSET % FLASH_SECTOR_SIZE == 0,
               "bond banks must be sector aligned");

// ports/common/smk_btstack_tlv.c
extern void smk_btstack_tlv_setup(const hal_flash_bank_t *bank_impl, void *bank_context);

void smk_rp2040_bond_tlv_setup(void) {
    smk_btstack_tlv_setup(pico_flash_bank_instance(), 0);
}
