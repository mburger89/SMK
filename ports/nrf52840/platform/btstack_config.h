// BTstack configuration for the SMK nRF52840 BLE HID keyboard (LE peripheral
// only). Modeled on ports/rp2040/platform/btstack_config.h — most of this is
// not transport-specific, and the RP2040 BLE build (Pico W / smk_kbd_rp2040)
// is the proven reference for these values, but this file deliberately
// diverges later on (LE device DB handling), a documented, correct
// difference from Task 7 — see that section below.

#pragma once

// BTstack features
#define ENABLE_BLE
#define ENABLE_LE_PERIPHERAL
#define ENABLE_LE_SECURE_CONNECTIONS
#define ENABLE_L2CAP_LE_CREDIT_BASED_FLOW_CONTROL_MODE
// BTstack logging is OFF: no hci_dump backend is ever installed (nothing calls hci_dump_init), so
// log_info()/log_error() were runtime no-ops that still cost 10-14 KB of format strings and call
// sites. To trace BTstack again, re-add `#define ENABLE_LOG_INFO` / `#define ENABLE_LOG_ERROR` and call
// hci_dump_init(hci_dump_embedded_stdout_get_instance()) in this port's BLE bring-up.
// ENABLE_PRINTF_HEXDUMP stays: hci_dump_embedded_stdout.c #errors without it.
#define ENABLE_PRINTF_HEXDUMP

// BTstack configuration. buffers, sizes, ...
#define HCI_OUTGOING_PRE_BUFFER_SIZE 4
#define HCI_ACL_PAYLOAD_SIZE (255 + 4)
#define HCI_ACL_CHUNK_SIZE_ALIGNMENT 4
#define MAX_NR_GATT_CLIENTS 0
#define MAX_NR_HCI_CONNECTIONS 1
#define MAX_NR_L2CAP_SERVICES 3
#define MAX_NR_L2CAP_CHANNELS 3
#define MAX_NR_LE_DEVICE_DB_ENTRIES 16
#define MAX_NR_SM_LOOKUP_ENTRIES 3
#define MAX_NR_WHITELIST_ENTRIES 16

// Limit number of ACL/SCO Buffer to use by stack to avoid shared bus contention
#define MAX_NR_CONTROLLER_ACL_BUFFERS 3
#define MAX_NR_CONTROLLER_SCO_PACKETS 3

// Enable and configure HCI Controller to Host Flow Control to avoid shared bus overrun
#define ENABLE_HCI_CONTROLLER_TO_HOST_FLOW_CONTROL
#define HCI_HOST_ACL_PACKET_LEN (255+4)
#define HCI_HOST_ACL_PACKET_NUM 3
#define HCI_HOST_SCO_PACKET_LEN 120
#define HCI_HOST_SCO_PACKET_NUM 3

// LE Device DB persistence (nrf52840dk): defining NVM_NUM_DEVICE_DB_ENTRIES
// selects btstack's flash-TLV-backed LE device DB (le_device_db_tlv.c) over the
// plain in-memory one. The TLV lives in two 4 KB flash banks
// (ports/common/BtstackFlashBank.swift + smk_btstack_tlv.c, linker symbols
// __smk_bond_store_start/end); without a TLV instance the device DB would not
// work, so smk_bond_storage_init() always installs one (btstack_tlv_none as the
// fallback when the region is invalid). Design:
// docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md 4.5.
//
// Neither ENABLE_TLV_FLASH_EXPLICIT_DELETE_FIELD nor ENABLE_TLV_FLASH_WRITE_ONCE
// is defined on purpose: the nRF52840 programs 4-byte words (get_alignment = 4),
// and a word may be written twice between erases, so BTstack's default delete
// (overwrite the tag word with zero after its first write) fits exactly. The
// explicit delete field is for the STM32WB's write-once 8-byte ECC double words.
// The shared backend's program() does not require an erased target, so that
// second write is allowed. (NVM_NUM_LINK_KEYS is classic Bluetooth only, and
// ENABLE_CLASSIC is not defined.)
#define NVM_NUM_DEVICE_DB_ENTRIES 16

// We don't give btstack a malloc, so use a fixed-size ATT DB.
#define MAX_ATT_DB_SIZE 512

// BTstack HAL configuration
#define HAVE_EMBEDDED_TIME_MS

// map btstack_assert onto a real fault instead of the RP2040/Pico SDK assert()
// this file's SDC path has no equivalent — sdc_fault_handler() in
// ble_hid_sdc.c halts the same way, so HAVE_ASSERT is intentionally left
// undefined here (btstack_assert falls back to its own default, a no-op
// unless HAVE_ASSERT is set — matching this build's other placeholder
// fault-handling, e.g. platform_glue.c's busy-loop halts).

// Some USB dongles take longer to respond to HCI reset (e.g. BCM20702A).
// Not applicable to the in-firmware SDC transport (no real UART/USB dongle
// negotiation happens), but harmless to keep for parity with the RP2040
// config's timeout tuning.
#define HCI_RESET_RESEND_TIMEOUT_MS 1000

#define ENABLE_SOFTWARE_AES128
#define ENABLE_MICRO_ECC_FOR_LE_SECURE_CONNECTIONS
