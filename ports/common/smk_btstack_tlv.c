// BTstack TLV (persistent key/value store) instance for the BLE ports that
// persist LE bonds: nrf52840dk and stm32wb. ports/common/BtstackFlashBank.swift
// builds the hal_flash_bank_t over the port's flash backend and calls in here.
//
// C on purpose: btstack_tlv_flash_bank_t's layout (and le_device_db_tlv's
// expectations) depend on config macros (ENABLE_TLV_FLASH_EXPLICIT_DELETE_FIELD,
// NVM_NUM_DEVICE_DB_ENTRIES), which is the vendor-struct case where a Swift
// mirror would be fragile. Design:
// docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md 4.5.

#include <stddef.h>
#include "btstack_config.h"
#include "btstack_tlv.h"
#include "btstack_tlv_none.h"
#include "btstack_tlv_flash_bank.h"
#include "ble/le_device_db_tlv.h"

static btstack_tlv_flash_bank_t smk_tlv_context;
static int smk_tlv_is_flash; // 0 while the none-TLV (or nothing) is installed

// BTstack's active bank (0/1), or -1 without flash-backed bond storage.
// Read by smk_bond_maintain (ports/common/BtstackFlashBank.swift).
int smk_btstack_tlv_current_bank(void) {
    if (!smk_tlv_is_flash) return -1;
    int b = (int)smk_tlv_context.current_bank;
    return (b == 0 || b == 1) ? b : -1;
}

#ifndef SMK_BOND_NO_SPARE_ERASE
// ports/common/BtstackFlashBank.swift. Not defined on the RP2040 family,
// whose pico-sdk bank erases through flash_safe_execute at runtime
// (SMK_BOND_NO_SPARE_ERASE, set by ports/rp2040/CMakeLists.txt).
extern void smk_bond_erase_spare_bank(int bank);
#endif

// Bonds persist in two flash banks. Runs before sm_init(), so le_device_db_init
// and SM's ER/IR key fetch both find the global TLV.
void smk_btstack_tlv_setup(const hal_flash_bank_t *bank_impl, void *bank_context) {
    const btstack_tlv_t *tlv = btstack_tlv_flash_bank_init_instance(&smk_tlv_context, bank_impl, bank_context);
    smk_tlv_is_flash = 1;
    btstack_tlv_set_instance(tlv, &smk_tlv_context);
    le_device_db_tlv_configure(tlv, &smk_tlv_context);
    // Blank the bank BTstack is not using, now, while no connection exists
    // (a runtime migration erase can be refused by CPU2 during one). BTstack
    // skips its own erase when the migration target is already blank.
#ifndef SMK_BOND_NO_SPARE_ERASE
    if (smk_tlv_context.current_bank == 0 || smk_tlv_context.current_bank == 1) {
        smk_bond_erase_spare_bank(1 - smk_tlv_context.current_bank);
    }
#endif
}

// Fallback when the flash backend is disabled or its region is invalid: bonding
// does NOT work at all. btstack_tlv_none's get_tag always returns 0 and
// store_tag does nothing, so keys are not retained even within one session
// (no RAM backend: it would cost 8 KB, and this path is only reached on a
// misconfigured SFSA/region). A none-TLV is installed (rather than none at
// all) because le_device_db_tlv dereferences its TLV unconditionally.
void smk_btstack_tlv_setup_none(void) {
    const btstack_tlv_t *tlv = btstack_tlv_none_init_instance();
    btstack_tlv_set_instance(tlv, NULL);
    le_device_db_tlv_configure(tlv, NULL);
}
