// BLE HID glue for NUCLEO-WB55RG — same SMK BLE contract as
// ports/nrf52840/platform/ble_hid_sdc.c and
// ports/rp2040/platform/ble_hid_kbd_uart.c (init_ble_hid() /
// send_keyboard_report()), but the controller here is CPU2: a Cortex-M0+
// on the same die running ST's own prebuilt wireless-coprocessor firmware,
// reached over the IPCC mailbox rather than a UART or an in-image library.
//
// *** STATUS: build-only, no hardware verification. Every step below is a
// deliberate translation of a documented contract in the Task-6-vendored
// transport layer (platform/tl.h, shci_tl.h, shci.h, tl_mbox.c) and of
// BTstack's own STM32WB55 reference port, but nothing here has been
// exercised on real silicon. ***
//
// ---------------------------------------------------------------------------
// Why this file does NOT go through the vendored hci_tl.c
// ---------------------------------------------------------------------------
// Task 6 vendored ST's whole `interface/patterns/ble_thread/tl` directory,
// including hci_tl.c/hci_tl_if.c. Those two are deliberately NOT part of
// this target's source list any more (see ports/stm32wb/CMakeLists.txt's
// stm32wb_ipcc_srcs comment), for two independent reasons found by reading
// the real vendored code:
//
//   1. Symbol collision. hci_tl.h:185 declares
//        void hci_init(void(* UserEvtRx)(void* pData), void* pConf);
//      and hci_tl.c:68 defines it. BTstack's src/hci.c defines a function
//      with the same C-linkage name and a completely different signature
//      (`void hci_init(const hci_transport_t *, const void *)`). Both
//      objects are unconditionally part of the link, so keeping hci_tl.c
//      is a hard multiple-definition link error, not a stylistic choice.
//
//   2. It would swallow half the HCI event stream. hci_tl.c's
//      TlEvtReceived() (hci_tl.c:275-289) routes Command Complete
//      (TL_BLEEVT_CC_OPCODE) and Command Status (TL_BLEEVT_CS_OPCODE)
//      events into a *separate* queue (HciCmdEventQueue) that is drained
//      only by hci_send_req() — ST's own blocking ACI/HCI request API,
//      which BTstack never calls. Only "asynchronous" events reach
//      hci_user_evt_proc(). BTstack is the HCI *host* here and needs every
//      event, Command Complete/Status very much included (its init state
//      machine is driven by them), so that split is exactly wrong for this
//      integration.
//
// This is also precisely what BTstack's own reference port for this chip
// does: ~/btstack/port/stm32-wb55xx-nucleo-freertos/Makefile:91-96 builds
// shci_tl.c, shci_tl_if.c, tl_mbox.c, shci.c and stm_list.c — and no
// hci_tl.c. Its port/btstack_port.c talks to TL_BLE_Init()/TL_BLE_SendCmd()/
// TL_BLE_SendAclData() (tl.h:291-293) directly. This file follows that
// same design, adapted from FreeRTOS to this project's cooperative
// single-loop, no-RTOS style.
//
// Consequence for Task 6's two deliberately-unstubbed symbols: only
// shci_notify_asynch_evt() is still referenced (shci_tl.c:127, 142 and 230
// — the `void (*)(void*)` signature is read straight off shci_tl.h:108 and
// off those three real call sites, all of which pass
// `(void*) &SHciAsynchEventQueue`). hci_notify_asynch_evt() was referenced
// only from hci_tl.c (lines 131, 146, 285) and has no caller left in the
// link, so it is intentionally not defined here rather than added as dead
// code.

#include <stdint.h>
#include <string.h>

// --- BTstack ---------------------------------------------------------------
// Included before the ST headers on purpose: stm32_wpan_common.h #undefs and
// redefines a batch of very generic macro names (MIN/MAX/ALIGN/TRUE/FALSE/
// PAUSE/...), and BTstack's headers should be parsed with the compiler's own
// notion of those, not ST's.
#include "btstack.h"                 // pulls in hci.h / btstack_run_loop.h / bluetooth.h
#include "btstack_run_loop_embedded.h"
#include "hal_time_ms.h"             // hal_time_ms() — implemented below
#include "hal_cpu.h"                 // hal_cpu_* — implemented below
#include "hci_transport.h"

// The HID-over-GATT half of this port (GATT/SM/advertising setup, HID event
// handling, send_keyboard_report) is the shared ports/common/BleHidGatt.swift
// — this file keeps only the CPU2/IPCC transport bring-up. The Swift setup
// ends with hci_power_control(HCI_POWER_ON), so it must run last in
// init_ble_hid() below.
//
// Why the transport itself deliberately stays C (the documented
// mirror-fallback case, unlike the nRF52840 port whose transport is now
// Swift — ports/nrf52840/BleHidSdc.swift): nearly every function below
// reads or writes fields of the VENDORED transport layer's types —
// TL_EvtPacket_t/TL_AclDataPacket_t payload unions, tListNode intrusive
// links, TL_BLE_InitConf_t/TL_MM_Config_t/SHCI_TL_HciInitConf_t configs,
// and the 30-field SHCI_C2_Ble_Init_Cmd_Packet_t. Mirroring those in Swift
// would (a) hand-replicate layouts of structs that ST revises between
// CubeWB releases, and (b) silently break this project's vendoring policy
// that a CubeWB re-sync is a straight file copy — the C compiler checks
// this file's designated initializers against the refreshed headers at
// every build, which a Swift mirror can't. The SRAM2A PLACE_IN_SECTION
// mailbox buffers additionally need exact section attributes matched to
// the linker script. The genuinely ST-independent register work that used
// to live here (LSE/RF-wakeup clock, IPCC reset) is Swift
// (ClockInit.swift/HwIpcc.swift).
extern void smk_ble_hid_gatt_setup(void);
// ports/common/BtstackFlashBank.swift: installs the global TLV (flash-bank
// backed bonds, or the none fallback) and configures le_device_db_tlv.
extern void smk_bond_storage_init(void);

// --- CMSIS device (RCC/PWR/SysTick register definitions) -------------------
#include "stm32wbxx.h"

// --- Task 6's vendored IPCC mailbox transport layer ------------------------
#include "stm32_wpan_common.h"       // PLACE_IN_SECTION / ALIGN / DIVC
#include "stm_list.h"                // LST_* — IRQ-safe intrusive list, used as the event FIFO
#include "tl.h"                      // TL_Init/TL_Enable/TL_BLE_*/TL_MM_* + packet types
#include "shci_tl.h"                 // shci_init(), tSHCI_UserEvtRxParam, shci_user_evt_proc()
#include "shci.h"                    // SHCI_C2_BLE_Init(), SHCI_EVTCODE, SHCI_SUB_EVT_CODE_READY

// ===========================================================================
// CPU2 / BLE stack configuration
// ===========================================================================
// Values taken from ST's own app_conf.h for this exact board
// (~/STM32CubeWB/Projects/P-NUCLEO-WB55.Nucleo/Applications/BLE/BLE_HeartRate/
// Core/Inc/app_conf.h), except where noted. Reproduced here rather than
// vendoring app_conf.h, which is a ~450-line CubeMX-generated file whose
// other 90% (LPM, sequencer, trace, RTC/hw-timer-server, ST-host-stack
// feature switches) this project deliberately does not have.

#define SMK_BLE_NUM_LINK                 1      /* ST default is 2; this keyboard is a
                                                   single-connection peripheral, and
                                                   btstack_config.h's
                                                   MAX_NR_HCI_CONNECTIONS is 1 to match. */
#define SMK_BLE_NUM_GATT_ATTRIBUTES      0      /* ignored by CPU2 in LL_ONLY mode */
#define SMK_BLE_NUM_GATT_SERVICES        0      /* ignored by CPU2 in LL_ONLY mode */
#define SMK_BLE_ATT_VALUE_ARRAY_SIZE     0      /* ignored by CPU2 in LL_ONLY mode */
#define SMK_BLE_MAX_ATT_MTU              156    /* ignored in LL_ONLY; ST's default kept */
#define SMK_BLE_DATA_LENGTH_EXTENSION    1
#define SMK_BLE_PREPARE_WRITE_LIST_SIZE  0x3A   /* ignored in LL_ONLY; BTstack's WB55 port value */
#define SMK_BLE_MBLOCK_COUNT             0x79   /* overwritten by CPU2 in LL_ONLY; ditto */
#define SMK_BLE_PERIPHERAL_SCA           500
#define SMK_BLE_CENTRAL_SCA              0
#define SMK_BLE_MAX_CONN_EVENT_LENGTH    0xFFFFFFFF
#define SMK_BLE_HSE_STARTUP_TIME         0x148
#define SMK_BLE_VITERBI_MODE             1
#define SMK_BLE_MAX_COC_INITIATOR_NBR    32
#define SMK_BLE_MIN_TX_POWER             (-40)
#define SMK_BLE_MAX_TX_POWER             (6)
#define SMK_BLE_MAX_ADV_SET_NBR          3      /* only used when OPTIONS_EXT_ADV is set */
#define SMK_BLE_MAX_ADV_DATA_LEN         1650   /* likewise */
#define SMK_BLE_TX_PATH_COMPENS          0
#define SMK_BLE_RX_PATH_COMPENS          0
#define SMK_BLE_MAX_ADD_EATT_BEARERS     4

// LsSource bit field, shci.h:706-711. NOCALIB | OTHER_DEV (this is a plain
// WB55 SoC, not a WB5M module) | CLK_LSE — matches ST's own non-STM32WB5Mxx
// branch. ClockInit.swift's smk_enable_lse_and_rf_wakeup_clock() (called
// from init_ble_hid below) actually starts that LSE.
#define SMK_BLE_LS_SOURCE  (SHCI_C2_BLE_INIT_CFG_BLE_LS_NOCALIB   \
                          | SHCI_C2_BLE_INIT_CFG_BLE_LS_OTHER_DEV \
                          | SHCI_C2_BLE_INIT_CFG_BLE_LS_CLK_LSE)

// THE key divergence from ST's own BLE examples: LL_ONLY. ST's app_conf.h
// defaults to SHCI_C2_BLE_INIT_OPTIONS_LL_HOST, i.e. CPU2 runs both the
// link layer *and* ST's BLE host (GAP/GATT/SM) and the application drives it
// over ACI. Here BTstack is the host, so CPU2 must expose a plain HCI
// controller and nothing above it — exactly what
// SHCI_C2_BLE_INIT_OPTIONS_LL_ONLY (shci.h:655) selects, and what BTstack's
// own WB55 port passes (CFG_BLE_LL_ONLY = 1, its app_conf.h:131).
// NOTE: this also means the "HCI only"/"LL only" CPU2 firmware binary
// (stm32wb5x_BLE_HCILayer_fw.bin) is the one that must be flashed to CPU2 —
// the full-stack binary would reject it. Not verifiable in this build-only
// pass; called out for hardware bring-up.
#define SMK_BLE_OPTIONS    (SHCI_C2_BLE_INIT_OPTIONS_LL_ONLY               \
                          | SHCI_C2_BLE_INIT_OPTIONS_WITH_SVC_CHANGE_DESC  \
                          | SHCI_C2_BLE_INIT_OPTIONS_DEVICE_NAME_RW        \
                          | SHCI_C2_BLE_INIT_OPTIONS_NO_EXT_ADV            \
                          | SHCI_C2_BLE_INIT_OPTIONS_NO_CS_ALGO2           \
                          | SHCI_C2_BLE_INIT_OPTIONS_FULL_GATTDB_NVM       \
                          | SHCI_C2_BLE_INIT_OPTIONS_GATT_CACHING_NOTUSED  \
                          | SHCI_C2_BLE_INIT_OPTIONS_POWER_CLASS_2_3)
#define SMK_BLE_OPTIONS_EXT  0

// ===========================================================================
// Mailbox buffers (SRAM2A)
// ===========================================================================
// CPU2 can only address SRAM2A/SRAM2B, so every buffer whose address is
// handed to the mailbox has to live there. PLACE_IN_SECTION's expansion is
// __attribute__((section(name))) with the name used verbatim, no leading dot
// (stm32_wpan_common.h:138) — the linker script's MB_MEM1/MB_MEM2 output
// sections (ports/stm32wb/linker/STM32WB55RGVx_FLASH.ld:192-208) match those
// exact names and place them in MAILBOX_RAM at 0x20030000.
//
// Sizes and section assignment are copied from BTstack's WB55 port
// (port/btstack_port.c:200-209), which in turn matches ST's own
// app_conf.h/app_entry.c pairing. Queue length and payload size are ST's
// defaults (CFG_TLBLE_EVT_QUEUE_LENGTH 5, CFG_TLBLE_MOST_EVENT_PAYLOAD_SIZE
// 255 — app_conf.h:409/419).
#define SMK_TLBLE_EVT_QUEUE_LENGTH        5
#define SMK_TLBLE_MOST_EVENT_PAYLOAD_SIZE 255
#define SMK_TL_BLE_EVENT_FRAME_SIZE       (TL_EVT_HDR_SIZE + SMK_TLBLE_MOST_EVENT_PAYLOAD_SIZE)
#define SMK_EVT_POOL_SIZE                                            \
    (SMK_TLBLE_EVT_QUEUE_LENGTH * 4 *                                \
     DIVC((sizeof(TL_PacketHeader_t) + SMK_TL_BLE_EVENT_FRAME_SIZE), 4))

PLACE_IN_SECTION("MB_MEM1") ALIGN(4) static TL_CmdPacket_t BleCmdBuffer;
PLACE_IN_SECTION("MB_MEM2") ALIGN(4) static uint8_t        EvtPool[SMK_EVT_POOL_SIZE];
PLACE_IN_SECTION("MB_MEM2") ALIGN(4) static TL_CmdPacket_t SystemCmdBuffer;
PLACE_IN_SECTION("MB_MEM2") ALIGN(4) static uint8_t        SystemSpareEvtBuffer[sizeof(TL_PacketHeader_t) + TL_EVT_HDR_SIZE + 255];
PLACE_IN_SECTION("MB_MEM2") ALIGN(4) static uint8_t        BleSpareEvtBuffer[sizeof(TL_PacketHeader_t) + TL_EVT_HDR_SIZE + 255];
PLACE_IN_SECTION("MB_MEM2") ALIGN(4) static uint8_t        HciAclDataBuffer[sizeof(TL_PacketHeader_t) + 5 + 251];

// ===========================================================================
// BTstack HAL (hal_time_ms.h / hal_cpu.h)
// ===========================================================================
// btstack_config.h sets HAVE_EMBEDDED_TIME_MS, so btstack_run_loop_embedded.c
// calls hal_time_ms() for "now" and for every timer deadline.
//
// The 1 ms clock is the shared SysTick clock (ports/common/SysTickClock.swift:
// smk_systick_start() runs from main(), SysTick_Handler counts), which is also
// what paces the scan loop. BTstack's HCI init state machine uses real
// timeouts (btstack_config.h's HCI_RESET_RESEND_TIMEOUT_MS), so it needs a
// genuine millisecond clock rather than a per-call counter.
extern uint32_t smk_now_ms(void);

uint32_t hal_time_ms(void) {
    return smk_now_ms();
}

void hal_cpu_disable_irqs(void) {
    __disable_irq();
}

void hal_cpu_enable_irqs(void) {
    __enable_irq();
}

void hal_cpu_enable_irqs_and_sleep(void) {
    // Deliberately no WFE/WFI, same call as ble_hid_sdc.c made: this
    // project's main loop is cooperative busy-polling throughout
    // (platform_glue.c's smk_platform_poll is a spin on the SysTick clock, not a real sleep), and
    // with no hardware in hand there is nothing to confirm a real sleep
    // wakes back up correctly. Costs power, cannot hang.
    __enable_irq();
}

// ===========================================================================
// Step 1: clocks CPU2 needs, then the CPU2 boot sequence
// ===========================================================================

// The radio's low-speed/wakeup clock. ClockInit.swift (Task 2) brings up
// HSE/HSI48/CRS but deliberately never touches the backup domain — nothing
// before this task needed LSE. CPU2's link layer does: SMK_BLE_LS_SOURCE
// above tells it CLK_LSE, and RCC_CSR's RFWKPSEL field selects which clock
// actually feeds the RF wakeup logic. Implemented in Swift alongside the
// rest of this port's clock bring-up — see ClockInit.swift's
// smk_enable_lse_and_rf_wakeup_clock() for the register-level details.
extern void smk_enable_lse_and_rf_wakeup_clock(void);

// "ipcc_reset" per BTstack's WB55 port (btstack_port.c:260-294), run before
// TL_Init() so leftover channel flags from a CPU1-only reset can't present
// as phantom traffic. Implemented in Swift alongside the rest of the IPCC
// hardware layer — see HwIpcc.swift's smk_ipcc_reset().
extern void smk_ipcc_reset(void);

typedef enum {
    CPU2_STATE_RESET,
    CPU2_STATE_WAIT_FOR_STARTED,
    CPU2_STATE_W2_INIT_BLE,
    CPU2_STATE_READY,
} cpu2_state_t;

static volatile cpu2_state_t cpu2_state = CPU2_STATE_RESET;

// 1 once CPU2 has accepted SHCI_C2_BLE_Init (so its radio may be running and
// SHCI commands are answered). FlashBackend.swift gates the CPU1/CPU2 flash
// sharing protocol (SEM7, SHCI erase activity) on it.
int smk_wb_cpu2_ready(void) {
    return cpu2_state == CPU2_STATE_READY;
}

// Latched by shci_cmd_resp_wait() the first time CPU2 fails to answer a
// system command within SMK_SHCI_RESP_TIMEOUT_MS, and never cleared. Written
// from main context only; volatile because FlashBackend.swift reads it
// through a function call that the compiler could otherwise fold.
static volatile int cpu2_unresponsive;
static volatile int ble_init_failed; // main context only

// 1 once any SHCI command has timed out. Only a command sent after CPU2 was
// released from reset can ever time out, so a set latch also means "CPU2 was
// started". FlashBackend.swift refuses every further flash run when this is
// set (see the "Command-response wait" note below for why).
int smk_wb_cpu2_unresponsive(void) {
    return cpu2_unresponsive;
}

// Sends SHCI_OPCODE_C2_BLE_INIT, i.e. "start the BLE stack on CPU2 with this
// configuration". shci.h:1192 declares
//   SHCI_CmdStatus_t SHCI_C2_BLE_Init(SHCI_C2_Ble_Init_Cmd_Packet_t *pCmdPacket);
// and shci.c implements it on top of shci_tl.c's shci_send(), which blocks in
// shci_cmd_resp_wait() until CPU2's command response comes back (see the
// "command response wait" note further down).
//
// Field order below follows the vendored shci.h:382-643
// SHCI_C2_Ble_Init_Cmd_Param_t declaration, cross-checked one-for-one
// against ST's own initializer at
// BLE_HeartRate/STM32_WPAN/App/app_ble.c:264-297. The struct's last two
// fields (extra_data_buffer/extra_data_buffer_size) are zeroed; ST's own
// initializer omits them entirely and relies on partial-initializer
// zero-filling, but spelling them out silences -Wmissing-field-initializers
// and, more usefully, makes a future CubeWB that grows the struct again fail
// loudly here instead of silently.
static SHCI_CmdStatus_t ble_init_and_start(void) {
    SHCI_C2_Ble_Init_Cmd_Packet_t ble_init_cmd_packet = {
        { { 0, 0, 0 } },                    /* Header — unused, filled in by shci.c */
        {
            0,                              /* pBleBufferAddress: NOT USED, shall be 0 */
            0,                              /* BleBufferSize:     NOT USED, shall be 0 */
            SMK_BLE_NUM_GATT_ATTRIBUTES,
            SMK_BLE_NUM_GATT_SERVICES,
            SMK_BLE_ATT_VALUE_ARRAY_SIZE,
            SMK_BLE_NUM_LINK,
            SMK_BLE_DATA_LENGTH_EXTENSION,
            SMK_BLE_PREPARE_WRITE_LIST_SIZE,
            SMK_BLE_MBLOCK_COUNT,
            SMK_BLE_MAX_ATT_MTU,
            SMK_BLE_PERIPHERAL_SCA,
            SMK_BLE_CENTRAL_SCA,
            SMK_BLE_LS_SOURCE,
            SMK_BLE_MAX_CONN_EVENT_LENGTH,
            SMK_BLE_HSE_STARTUP_TIME,
            SMK_BLE_VITERBI_MODE,
            SMK_BLE_OPTIONS,
            0,                              /* HwVersion — filled in by CPU2 */
            SMK_BLE_MAX_COC_INITIATOR_NBR,
            SMK_BLE_MIN_TX_POWER,
            SMK_BLE_MAX_TX_POWER,
            SHCI_C2_BLE_INIT_RX_MODEL_AGC_RSSI_LEGACY,
            SMK_BLE_MAX_ADV_SET_NBR,
            SMK_BLE_MAX_ADV_DATA_LEN,
            SMK_BLE_TX_PATH_COMPENS,
            SMK_BLE_RX_PATH_COMPENS,
            SHCI_C2_BLE_INIT_BLE_CORE_5_4,
            SMK_BLE_OPTIONS_EXT,
            SMK_BLE_MAX_ADD_EATT_BEARERS,
            NULL,                           /* extra_data_buffer: only needed by host
                                               commands this LL_ONLY build never issues */
            0,                              /* extra_data_buffer_size */
        }
    };

    return SHCI_C2_BLE_Init(&ble_init_cmd_packet);
}

// ===========================================================================
// Step 2: hci_transport_t bridge
// ===========================================================================

static void (*transport_packet_handler)(uint8_t packet_type, uint8_t *packet, uint16_t size);
static btstack_data_source_t transport_data_source;
// volatile: set from IPCC TX interrupt context (ble_acl_acknowledged), read
// from the run loop (transport_can_send_packet_now).
static volatile int hci_acl_can_send_now;

// Received-but-not-yet-delivered HCI event/ACL packets. BTstack's WB55 port
// uses a FreeRTOS queue here; this project has no RTOS, so the packets are
// chained through their own TL_PacketHeader_t (next/prev — tl.h:65-69, the
// first member of every TL_EvtPacket_t) using ST's stm_list.c. Every LST_*
// entry point brackets its body with __disable_irq()/__set_PRIMASK
// (stm_list.c:56-113), which is exactly the IRQ-vs-main-loop mutual
// exclusion needed here — ST's own hci_tl.c uses these lists for the same
// purpose from the same two contexts.
static tListNode hci_evt_queue;

// --- callbacks handed to the vendored transport layer ---

// TL_SYS_InitConf_t.IoBusCallBackUserEvt path: shci_tl.c's TlUserEvtReceived
// queues the packet and calls shci_notify_asynch_evt(); shci_user_evt_proc()
// then dequeues it and calls the UserEvtRx callback registered by
// shci_init(). The argument is a `tSHCI_UserEvtRxParam *` (shci_tl.c:102-104,
// shci_tl.h:70-74), NOT a bare packet — writing back .status is how the
// application can ask for the event to be re-queued; leaving it at
// SHCI_TL_UserEventFlow_Enable (as set by shci_user_evt_proc before the call)
// means "done, release the buffer".
static void sys_evt_received(void *pdata) {
    if (pdata == NULL) return;

    tSHCI_UserEvtRxParam *user_event = (tSHCI_UserEvtRxParam *)pdata;
    TL_EvtPacket_t *evt_packet = user_event->pckt;
    if (evt_packet == NULL) return;

    TL_EvtSerial_t *shci_evt = &evt_packet->evtserial;

    // shci.h:57 SHCI_EVTCODE == 0xFF (vendor-specific event code); the
    // sub-event code is the first 16-bit LE field of the payload, and
    // SHCI_SUB_EVT_CODE_READY (shci.h:65) is CPU2's "wireless firmware is
    // up" announcement. This is the real wait mechanism the brief asked to
    // be traced rather than guessed: there is no polling API — CPU2 pushes
    // this asynchronous system event up the system channel after
    // TL_Enable() releases it from reset.
    if (shci_evt->evt.evtcode == SHCI_EVTCODE) {
        if (little_endian_read_16(shci_evt->evt.payload, 0) == SHCI_SUB_EVT_CODE_READY) {
            if (cpu2_state == CPU2_STATE_WAIT_FOR_STARTED) {
                cpu2_state = CPU2_STATE_W2_INIT_BLE;
                btstack_run_loop_poll_data_sources_from_irq();
            }
        }
    }
}

// TL_BLE_InitConf_t.IoBusEvtCallBack — called from tl_mbox.c in IPCC RX
// interrupt context with a complete HCI event (or ACL packet) sitting in a
// mailbox buffer that stays ours until TL_MM_EvtDone() releases it.
static void ble_evt_received(TL_EvtPacket_t *hcievt) {
    LST_insert_tail(&hci_evt_queue, (tListNode *)hcievt);
    btstack_run_loop_poll_data_sources_from_irq();
}

// TL_BLE_InitConf_t.IoBusAclDataTxAck — CPU2 has consumed the ACL buffer.
static void ble_acl_acknowledged(void) {
    hci_acl_can_send_now = 1;
    btstack_run_loop_poll_data_sources_from_irq();
}

// --- main-context delivery -------------------------------------------------

static void transport_send_hardware_error(uint8_t error_code) {
    uint8_t event[] = { HCI_EVENT_HARDWARE_ERROR, 1, error_code };
    transport_packet_handler(HCI_EVENT_PACKET, &event[0], sizeof(event));
}

static void transport_notify_packet_send(void) {
    uint8_t event[] = { HCI_EVENT_TRANSPORT_PACKET_SENT, 0 };
    transport_packet_handler(HCI_EVENT_PACKET, &event[0], sizeof(event));
}

static void transport_notify_ready(void) {
    uint8_t event[] = { HCI_EVENT_TRANSPORT_READY, 0 };
    transport_packet_handler(HCI_EVENT_PACKET, &event[0], sizeof(event));
}

static void transport_deliver_hci_packets(void) {
    while (LST_is_empty(&hci_evt_queue) == FALSE) {
        TL_EvtPacket_t *hcievt;
        LST_remove_head(&hci_evt_queue, (tListNode **)&hcievt);

        switch (hcievt->evtserial.type) {
            case HCI_EVENT_PACKET:  // == TL_BLEEVT_PKT_TYPE (0x04)
                // evtserial.evt is {evtcode, plen, payload...}; BTstack wants
                // the event starting at evtcode, length = plen + 2 header bytes.
                transport_packet_handler(hcievt->evtserial.type,
                                         (uint8_t *)&hcievt->evtserial.evt,
                                         hcievt->evtserial.evt.plen + 2);
                break;

            case HCI_ACL_DATA_PACKET: {  // == TL_ACL_DATA_PKT_TYPE (0x02)
                TL_AclDataSerial_t *acl = &(((TL_AclDataPacket_t *)hcievt)->AclDataSerial);
                // Skip the 1-byte packet-type prefix; length = 4-byte ACL
                // header (handle + length) + payload.
                transport_packet_handler(acl->type, &((uint8_t *)acl)[1], acl->length + 4);
                break;
            }

            default:
                transport_send_hardware_error(0x01);
                break;
        }

        TL_MM_EvtDone(hcievt);  // hand the mailbox buffer back to CPU2's memory manager
    }
}

static void transport_process(btstack_data_source_t *ds, btstack_data_source_callback_type_t callback_type) {
    (void)ds;
    if (callback_type != DATA_SOURCE_CALLBACK_POLL) return;

    // Drains the system channel; may re-enter sys_evt_received() above.
    shci_user_evt_proc();

    if (cpu2_state == CPU2_STATE_W2_INIT_BLE) {
        cpu2_state = CPU2_STATE_READY;
        if (ble_init_and_start() == SHCI_Success) {
            transport_notify_ready();
        } else {
            // BLE_Init timed out (smk_wb_cpu2_unresponsive() is then set) or
            // CPU2 rejected it. Either way no HCI controller exists, so
            // HCI_EVENT_TRANSPORT_READY is never delivered: BTstack stays
            // parked in HCI_STATE_INITIALIZING (it waits for that event with
            // no timer of its own, so it neither retries nor sends HCI
            // commands), BLE never advertises, and everything else keeps
            // running: the scan loop, USB HID and the keymap store (the
            // latter only if CPU2 still answered; see FlashBackend.swift).
            // cpu2_state stays READY on a rejection, because CPU2 is alive
            // and the flash-sharing protocol must keep running against it.
            ble_init_failed = 1;
        }
    }

    transport_deliver_hci_packets();
}

// --- hci_transport_t -------------------------------------------------------
// Called by BTstack's hci.c when hci_power_control(HCI_POWER_ON) transitions
// the stack to INITIALIZING. Everything CPU2-related happens here, so CPU2
// is not released from reset until BTstack is actually ready to talk to it.
static void transport_init(const void *transport_config) {
    (void)transport_config;

    btstack_run_loop_set_data_source_handler(&transport_data_source, &transport_process);
    btstack_run_loop_enable_data_source_callbacks(&transport_data_source, DATA_SOURCE_CALLBACK_POLL);
    btstack_run_loop_add_data_source(&transport_data_source);

    LST_init_head(&hci_evt_queue);
    hci_acl_can_send_now = 1;
    cpu2_state = CPU2_STATE_WAIT_FOR_STARTED;

    smk_ipcc_reset();

    // --- the CPU2 boot sequence proper, in the order tl.h/shci_tl.h document ---

    // 1. TL_Init() (tl.h:286) fills in TL_RefTable — the mailbox reference
    //    table CPU2 finds at the fixed SRAM2A base (IPCCDBA option byte) —
    //    and calls HW_IPCC_Init() (HwIpcc.swift) to clock IPCC and enable
    //    both NVIC lines. CPU2 is still in reset at this point.
    TL_Init();

    // 2. shci_init() (shci_tl.h:167) registers the system channel: our
    //    UserEvtRx callback plus the command buffer CPU2 will write
    //    responses into. Internally shci_register_io_bus() points the io
    //    ops at TL_SYS_Init/TL_SYS_SendCmd (shci_tl_if.c) and TlInit() calls
    //    TL_SYS_Init(), which arms the system receive channel.
    //    StatusNotCallBack is optional (shci_tl.c:200-213 null-checks it).
    {
        SHCI_TL_HciInitConf_t shci_init_config;
        shci_init_config.p_cmdbuffer = (uint8_t *)&SystemCmdBuffer;
        shci_init_config.StatusNotCallBack = NULL;
        shci_init(sys_evt_received, (void *)&shci_init_config);
    }

    // 3. TL_MM_Init() (tl.h:338) publishes the spare-event buffers and the
    //    asynchronous-event pool CPU2 allocates its event packets from.
    //    Must happen before CPU2 starts, or it has nowhere to put events.
    {
        // Zero-initialized, deliberately: TL_MM_Config_t (tl.h:174-182) has
        // six fields, and TL_MM_Init() copies ALL of them into the shared
        // mailbox reference table that CPU2 reads. The two this port has no
        // use for (p_TracesEvtPool/TracesEvtPoolSize, for ST's trace
        // channel, which is never enabled here) would otherwise be published
        // to the other processor as uninitialized stack garbage — including
        // a garbage pointer.
        TL_MM_Config_t tl_mm_config = {0};
        tl_mm_config.p_BleSpareEvtBuffer = BleSpareEvtBuffer;
        tl_mm_config.p_SystemSpareEvtBuffer = SystemSpareEvtBuffer;
        tl_mm_config.p_AsynchEvtPool = EvtPool;
        tl_mm_config.AsynchEvtPoolSize = SMK_EVT_POOL_SIZE;
        TL_MM_Init(&tl_mm_config);
    }

    // 4. TL_Enable() (tl.h:285, tl_mbox.c:84-89) is a one-line wrapper around
    //    HW_IPCC_Enable(), which is where CPU2 actually comes out of reset:
    //    HwIpcc.swift's HW_IPCC_Enable() sets PWR_CR4's C2BOOT bit after
    //    arming the EXTI-line-41 wakeup path. This is the
    //    "HAL_PWREx_ReleaseCore-equivalent" the brief asked for — it already
    //    exists in Task 6's code, so there is nothing to duplicate here.
    //    From here on, CPU2 will eventually push SHCI_SUB_EVT_CODE_READY up
    //    the system channel; sys_evt_received() above catches it and
    //    transport_process() then sends SHCI_C2_BLE_Init.
    TL_Enable();

    // 5. BLE channel. Registers the command/ACL buffers and both RX
    //    callbacks, and arms the BLE receive channel (TL_BLE_Init ->
    //    HW_IPCC_BLE_Init). BTstack's WB55 port does this here, before the
    //    ready event, rather than after it (ST's own examples do it after);
    //    TL_BLE_Init only touches CPU1-side state and the IPCC mask, so
    //    either order is safe, and this follows the reference that was
    //    actually validated against BTstack.
    {
        TL_BLE_InitConf_t tl_ble_config;
        tl_ble_config.p_cmdbuffer = (uint8_t *)&BleCmdBuffer;
        tl_ble_config.p_AclDataBuffer = HciAclDataBuffer;
        tl_ble_config.IoBusEvtCallBack = ble_evt_received;
        tl_ble_config.IoBusAclDataTxAck = ble_acl_acknowledged;
        TL_BLE_Init((void *)&tl_ble_config);
    }
}

static int transport_open(void)  { return 0; }
static int transport_close(void) { return 0; }

static void transport_register_packet_handler(void (*handler)(uint8_t packet_type, uint8_t *packet, uint16_t size)) {
    transport_packet_handler = handler;
}

// Unlike ble_hid_sdc.c (whose transport is synchronous and therefore leaves
// this NULL — see its Critical #4 note), this transport really is
// asynchronous and must gate on CPU2 readiness and on ACL buffer ownership,
// so can_send_packet_now is provided AND every send is paired with an
// HCI_EVENT_TRANSPORT_PACKET_SENT via transport_notify_packet_send(). Those
// two go together: hci.c treats a non-NULL can_send_packet_now as "async
// transport, wait for the sent event before reusing the buffer".
static int transport_can_send_packet_now(uint8_t packet_type) {
    if (cpu2_state != CPU2_STATE_READY || ble_init_failed) return 0;
    switch (packet_type) {
        case HCI_COMMAND_DATA_PACKET: return 1;
        case HCI_ACL_DATA_PACKET:     return hci_acl_can_send_now;
        default:                      return 1;
    }
}

// TL_BLE_SendCmd/TL_BLE_SendAclData (tl.h:292-293) take (buffer, size), but
// tl_mbox.c ignores both arguments entirely: the payload must already be in
// the buffer registered via TL_BLE_InitConf_t, and the call just raises the
// IPCC flag for that channel. Passing (NULL, 0) is the documented usage and
// is what both ST's hci_tl.c (SendCmd: `hciContext.io.Send(0,0)`) and
// BTstack's WB55 port do.
static int transport_send_packet(uint8_t packet_type, uint8_t *packet, int size) {
    switch (packet_type) {
        case HCI_COMMAND_DATA_PACKET:
            // BTstack's HCI command packet is {opcode_lo, opcode_hi, plen,
            // params...} and TL_Cmd_t is {cmdcode:u16, plen:u8,
            // payload[255]} — identical layout, so a single memcpy at &cmd
            // fills cmdcode/plen/payload correctly. (BTstack's own WB55 port
            // additionally assigns cmd.plen = size just before this memcpy;
            // that store is dead, the memcpy overwrites it with the real
            // parameter length one byte in. Dropped rather than copied.)
            BleCmdBuffer.cmdserial.type = packet_type;
            memcpy((void *)&BleCmdBuffer.cmdserial.cmd, packet, size);
            TL_BLE_SendCmd(NULL, 0);
            transport_notify_packet_send();
            break;

        case HCI_ACL_DATA_PACKET:
            hci_acl_can_send_now = 0;
            ((TL_AclDataPacket_t *)HciAclDataBuffer)->AclDataSerial.type = packet_type;
            memcpy((void *)&(((TL_AclDataPacket_t *)HciAclDataBuffer)->AclDataSerial.handle), packet, size);
            TL_BLE_SendAclData(NULL, 0);
            transport_notify_packet_send();
            break;

        default:
            transport_send_hardware_error(0x01);
            return -1;
    }
    return 0;
}

// Field order verified against btstack/src/hci_transport.h.
static const hci_transport_t transport = {
    "stm32wb-ipcc",
    &transport_init,
    &transport_open,
    &transport_close,
    &transport_register_packet_handler,
    &transport_can_send_packet_now,
    &transport_send_packet,
    NULL, // set_baudrate
    NULL, // reset_link
    NULL, // set_sco_config
};

// ===========================================================================
// Command-response wait
// ===========================================================================
// shci_tl.c's shci_send() sets its own CmdRspStatusFlag to WAIT, kicks the
// IPCC, then blocks in shci_cmd_resp_wait(); the IPCC TX interrupt path
// (HW_IPCC_Tx_Handler -> HW_IPCC_SYS_CmdEvtNot -> tl_mbox.c's
// TL_SYS_CmdEvtReceived -> shci_tl.c's TlCmdEvtReceived) calls
// shci_cmd_resp_release() when CPU2 has answered. Both are __WEAK in
// shci_tl.c (236-252) and ST's defaults spin on CmdRspStatusFlag with no
// bound at all, so a CPU2 that never answers hangs CPU1 for good: USB HID
// included, since the callers are SHCI_C2_BLE_Init (boot) and
// SHCI_C2_SetFlashActivityControl / SHCI_C2_FLASH_EraseActivity (keymap
// COMMIT, FlashBackend.swift).
//
// This file therefore defines both (strong, so they win over the weak ones;
// only one definition of each is linked):
//
//  * Not BTstack's WB55 port's approach: that port replaces both with empty
//    no-ops and relies on FreeRTOS. Here an empty wait would let shci_send()
//    memcpy the response buffer before CPU2 has written it, and every
//    SHCI_C2_* caller would read a stale echo of its own command as the
//    status. The wait must really wait.
//  * shci_cmd_resp_release() sets our own volatile flag (it runs in the IPCC
//    ISR). shci_cmd_resp_wait() ignores ST's 33 s timeout argument and spins
//    on that flag for at most SMK_SHCI_RESP_TIMEOUT_MS on the SysTick clock
//    (smk_now_ms), which only advances because every caller runs in main
//    context with interrupts enabled (checked: FlashBackend.swift's PRIMASK
//    sections wrap single flash units only, never an SHCI call; BLE_Init
//    runs from the BTstack run loop). The IPCC interrupt that delivers the
//    response needs the same.
//  * Race freedom: the flag is only ever set by release and only ever cleared
//    by wait, after wait has consumed it. It starts at 0 (static), and
//    commands are strictly serial (shci_send is not re-entered), so a
//    response that arrives before wait starts is simply already in the flag,
//    and the clear after consumption leaves it 0 for the next command. There
//    is no clear at the start of wait, which is where the lost-wakeup race
//    would be. After a timeout the flag is left alone: a late response may
//    set it, but the latch below guarantees no further command is ever sent,
//    so nothing consumes it.
//  * On timeout the latch cpu2_unresponsive is set (smk_wb_cpu2_unresponsive)
//    and a failure command-complete is written into SystemCmdBuffer, because
//    shci_send() goes on to memcpy the "response" out of it. After a timeout
//    NO further SHCI command may be sent: a late answer from CPU2 to the
//    timed-out command would otherwise be taken for the answer to the next
//    one, and shci_send would also be writing a new command into a buffer
//    CPU2 may still be using. FlashBackend.swift enforces that.
//
// The only callers are SHCI_C2_BLE_Init() from transport_process() and the
// two flash-activity commands from FlashBackend.swift, all main context.
//
// Why this is C: both functions are strong overrides of C symbols, they share
// a file-static volatile flag with an ISR-called function, and the failure
// response is written through the vendored TL_* packed structs
// (tl.h:74-131), which Swift cannot mirror without hand-copying ST layouts.

#define SMK_SHCI_RESP_TIMEOUT_MS 2000u

// The closest vendored shci.h status value to "no answer": CPU2 never returns
// it for a system command (it is the FUS "command not supported" code), and
// any nonzero value reads as failure to the SHCI_C2_* callers (SHCI_Success
// is 0). It is only ever synthesised here.
#define SMK_SHCI_STATUS_TIMEOUT SHCI_FUS_CMD_NOT_SUPPORTED

static volatile uint32_t shci_resp_flag; // 1 = response released, not yet consumed

void shci_cmd_resp_release(uint32_t flag) {
    (void)flag;
    shci_resp_flag = 1;
}

// Writes what CPU2's command complete would look like into the system
// command buffer, as shci_send() reads it back: TL_EvtSerial_t at offset 0
// (shci_tl.c: memcpy(&p_rsp->evtserial, pCmdBuffer, evt.plen + TL_EVT_HDR_SIZE)),
// whose evt.payload is a TL_CcEvt_t {numcmd, cmdcode, payload[0] = status}.
// plen = numcmd(1) + cmdcode(2) + status(1) = 4, so the copy is
// TL_EVT_HDR_SIZE + 4 = 7 bytes: inside the callers' 16-byte
// TL_BLEEVT_CC_BUFFER_SIZE buffers after their 8-byte list header (8 left),
// and inside SystemCmdBuffer.
_Static_assert(TL_EVT_HDR_SIZE + 4 <= TL_BLEEVT_CC_PACKET_SIZE,
               "synthesised command complete must fit the callers' response buffers");

static void shci_synthesise_failure_response(void) {
    TL_EvtSerial_t *evt = (TL_EvtSerial_t *)&SystemCmdBuffer;
    TL_CcEvt_t *cc = (TL_CcEvt_t *)evt->evt.payload;
    evt->type = TL_BLEEVT_PKT_TYPE;
    evt->evt.evtcode = TL_BLEEVT_CC_OPCODE;
    evt->evt.plen = 4;
    cc->numcmd = 1;
    cc->cmdcode = 0;
    cc->payload[0] = SMK_SHCI_STATUS_TIMEOUT;
}

void shci_cmd_resp_wait(uint32_t timeout) {
    (void)timeout; // ST's 33 s default; see SMK_SHCI_RESP_TIMEOUT_MS
    uint32_t start = smk_now_ms();
    while (!shci_resp_flag) {
        if ((uint32_t)(smk_now_ms() - start) >= SMK_SHCI_RESP_TIMEOUT_MS) {
            cpu2_unresponsive = 1;
            shci_synthesise_failure_response();
            return;
        }
    }
    shci_resp_flag = 0;
}

// shci_tl.c:127/142/230 call this to say "an SHCI event is queued, please
// call shci_user_evt_proc() soon". Signature from shci_tl.h:108:
// `void shci_notify_asynch_evt(void* pdata)`. transport_process()'s POLL
// callback already calls shci_user_evt_proc() every tick, so all this has
// to do is make sure the run loop gets a chance to run promptly; the
// argument (always &SHciAsynchEventQueue) is not needed.
void shci_notify_asynch_evt(void *pdata) {
    (void)pdata;
    btstack_run_loop_poll_data_sources_from_irq();
}

// ===========================================================================
// Step 3: HID-over-GATT — shared ports/common/BleHidGatt.swift
// ===========================================================================

void init_ble_hid(void) {
    // Clocks CPU2's radio needs, before anything can release CPU2.
    smk_enable_lse_and_rf_wakeup_clock();

    // BTstack's memory pools are all NULL until this runs — same Critical #3
    // finding documented in ble_hid_sdc.c.
    btstack_memory_init();

    // Must precede hci_init(): hci.c registers timers and data sources
    // against whatever run loop is installed. Pumped once per scan tick from
    // platform_glue.c's smk_platform_poll via smk_ble_poll() below.
    btstack_run_loop_init(btstack_run_loop_embedded_get_instance());

    // Bond storage must precede sm_init() (inside smk_ble_hid_gatt_setup) so
    // le_device_db_init finds the TLV. CPU2 is still in reset here, so a
    // first-boot bank-0 erase takes the semaphore-2-only path.
    smk_bond_storage_init();

    hci_init(&transport, NULL);

    // GATT/SM/advertising setup + hci_power_control(HCI_POWER_ON), shared
    // Swift (ports/common/BleHidGatt.swift). The power-on at its end is
    // what triggers transport_init() above (and therefore the CPU2 boot
    // sequence) as hci.c transitions to INITIALIZING.
    smk_ble_hid_gatt_setup();
}

// Called every scan tick from platform_glue.c's smk_platform_poll. One call drives
// the whole BLE side: the embedded run loop's execute_once() fires due
// timers and then polls registered data sources, which is what invokes
// transport_process() above (shci_user_evt_proc, the CPU2-ready transition
// and SHCI_C2_BLE_Init, and HCI packet delivery into BTstack).
void smk_ble_poll(void) {
    btstack_run_loop_embedded_execute_once();
}
