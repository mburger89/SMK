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

// Bonds persist in two flash banks. Runs before sm_init(), so le_device_db_init
// and SM's ER/IR key fetch both find the global TLV.
void smk_btstack_tlv_setup(const hal_flash_bank_t *bank_impl, void *bank_context) {
    const btstack_tlv_t *tlv = btstack_tlv_flash_bank_init_instance(&smk_tlv_context, bank_impl, bank_context);
    btstack_tlv_set_instance(tlv, &smk_tlv_context);
    le_device_db_tlv_configure(tlv, &smk_tlv_context);
}

// Fallback when the flash backend is disabled or its region is invalid: bonds
// work but do not survive a reset. A none-TLV is installed (rather than none
// at all) because le_device_db_tlv dereferences its TLV unconditionally.
void smk_btstack_tlv_setup_none(void) {
    const btstack_tlv_t *tlv = btstack_tlv_none_init_instance();
    btstack_tlv_set_instance(tlv, NULL);
    le_device_db_tlv_configure(tlv, NULL);
}
