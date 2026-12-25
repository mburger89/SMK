// BTstack configuration for the SMK STM32WB55 (NUCLEO-WB55RG) BLE HID
// keyboard (LE peripheral only). Copied from
// ports/nrf52840/platform/btstack_config.h — almost none of this is
// transport-specific, and that port's values are themselves derived from the
// proven RP2040 BLE build — with two STM32WB-specific additions noted below,
// taken from BTstack's own reference port for this chip
// (~/btstack/port/stm32-wb55xx-nucleo-freertos/port/btstack_config.h).

#pragma once

// BTstack features
#define ENABLE_BLE
#define ENABLE_LE_PERIPHERAL
#define ENABLE_LE_SECURE_CONNECTIONS
// STM32WB-specific: BTstack's own WB55 port sets this. CPU2's controller
// requires LE Set Advertising Parameters to be re-issued after a random
// address change, otherwise advertising silently stops using the new
// address.
#define ENABLE_LE_SET_ADV_PARAMS_ON_RANDOM_ADDRESS_CHANGE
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

// No HCI controller-to-host flow control on this port (deliberately not
// ENABLE_HCI_CONTROLLER_TO_HOST_FLOW_CONTROL): with it, BTstack sends
// Host_Number_Of_Completed_Packets outside command credits, which could be
// written into the shared BLE command buffer while CPU2's answer to the
// previous command is still outstanding. Incoming data is already limited
// by CPU2's own event pool, whose buffers return only after delivery.

// LE Device DB persistence: bonds live in btstack's flash-TLV-backed LE device
// DB (le_device_db_tlv.c) over two flash banks (ports/common/BtstackFlashBank.swift
// and ports/stm32wb/FlashBackend.swift; pages 109/110). If the flash backend is
// disabled the TLV falls back to btstack_tlv_none, whose get_tag always fails,
// so bonding does not work at all (not even within one session). Same as BTstack's own WB55 port (port/btstack_config.h).
#define NVM_NUM_DEVICE_DB_ENTRIES 16
// Flash is ECC-protected in 8-byte double words, so a written word cannot be
// reprogrammed: delete via a separate delete field written once from erased,
// instead of rewriting the tag word with zeros.
#define ENABLE_TLV_FLASH_EXPLICIT_DELETE_FIELD
// #define NVM_NUM_LINK_KEYS 16 -- classic Bluetooth only (ENABLE_CLASSIC is
// not defined for this LE-only build), kept out entirely rather than left
// as a dead define.

// We don't give btstack a malloc, so use a fixed-size ATT DB.
#define MAX_ATT_DB_SIZE 512

// BTstack HAL configuration
#define HAVE_EMBEDDED_TIME_MS

// map btstack_assert onto a real fault instead of the RP2040/Pico SDK assert()
// this file's IPCC path has no equivalent, so HAVE_ASSERT is intentionally left
// undefined here (btstack_assert falls back to its own default, a no-op
// unless HAVE_ASSERT is set — matching this build's other placeholder
// fault-handling, e.g. platform_glue.c's busy-loop halts).

// Some USB dongles take longer to respond to HCI reset (e.g. BCM20702A).
// Not applicable to the IPCC mailbox transport (no real UART/USB dongle
// negotiation happens), but harmless to keep for parity with the RP2040
// config's timeout tuning. Unlike nRF52840, this port has a real 1ms
// SysTick behind hal_time_ms() (see BleHidWb.swift), so this timeout means
// real milliseconds here.
#define HCI_RESET_RESEND_TIMEOUT_MS 1000

#define ENABLE_SOFTWARE_AES128
#define ENABLE_MICRO_ECC_FOR_LE_SECURE_CONNECTIONS
