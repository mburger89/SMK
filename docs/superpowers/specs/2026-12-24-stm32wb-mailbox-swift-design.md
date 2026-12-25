# STM32WB mailbox layer in Swift (replaces ST's SLA0044 files)

Status: draft 2026-12-24, awaiting approval. Build-only; nothing here can run until a NUCLEO-WB55RG is on hand.

## Why

The repo is GPL-3.0. `ports/stm32wb/platform/` vendors ST's STM32CubeWB v1.24.0 IPCC transport layer,
whose `Middlewares/ST/STM32_WPAN/LICENSE.md` is SLA0044, and SLA0044 forbids GPL redistribution. So no
stm32wb build may be distributed today (CLAUDE.md, "License conflict"). The user chose to replace the
ST code with this project's own Swift, so that no ST source remains in the port.

## Goals, non-goals, anti-goals

- Goal: no ST-licensed or ST-derived file in the stm32wb build or in the repo's `ports/stm32wb/`. The CPU1 side of
  the CPU1/CPU2 mailbox protocol (shared tables, queues, system commands, BLE HCI transport) is new Swift.
- Goal: same behaviour as today: the same boot order, the same `SHCI_C2_BLE_Init` parameter values, the
  2 s bounded system-command wait with the permanent CPU2-unresponsive latch, and the same
  `smk_wb_cpu2_ready()` / `smk_wb_cpu2_unresponsive()` meaning for `FlashBackend.swift`.
- Non-goal: changing the radio stack (BTstack stays the host, CPU2 runs ST's HCI Layer firmware, which
  the user flashes separately and this repo does not distribute). Non-goal: Thread, Zigbee, MAC, LLD and
  FUS commands. Traces channel: initialise its table so CPU2 is happy, but drop trace events.
- Anti-goal: code translated from ST's source. The facts must come from documents and permissively
  licensed independent implementations (below), not from reading ST's `.c` files.
- Anti-goal: growing stm32wb past the size gate without saying so.

## Approaches (decided by the user, 2026-12-24)

1. Re-vendor the same files from Zephyr's `hal_stm32` (`lib/stm32wb`), which ships them under
   BSD-3-Clause with ST's copyright. Nine files are byte-identical to ours, `shci_tl.c` differs by Zephyr
   patch Z-WB-2. Cheap, but its README says some files are "made available under BSD-3 Clause for
   Zephyr", which leaves a licence question. **Rejected by the user.**
2. **Swift rewrite (chosen).** Removes every ST file. Large, unrunnable without hardware.
3. Re-vendor now, rewrite later. Rejected with 1.

## Fact sources (clean-room rule)

Allowed:
- ST application notes AN5289 Rev 18 (sections 4.7, 4.10, 8.6.5, 14.1, 14.2, 14.6) and AN5185 Rev 15
  (section 6), and RM0434 (IPCC, HSEM).
- Apache NuttX `arch/arm/src/stm32wb/stm32wb_mbox*.{c,h}` (Apache-2.0).
- embassy `embassy-stm32-wpan/src/wb/` (MIT OR Apache-2.0; use MIT). Not its `unsafe_linked_list.rs`,
  which says it was machine-translated from ST's C.
- This project's own choices, read from its existing files: boot order, timeouts, the 2 s latch
  semantics, BLE_Init parameter *values* as numbers, linker placement, `FlashBackend.swift`'s
  system-command use, `ports/nrf52840/BleHidSdc.swift`'s `hci_transport_t` mirror pattern.

**`HwIpcc.swift` and `platform/ble_hid_wb.c` count as ST-derived** (decided 2026-12-24 after the
builder check): `HwIpcc.swift` says it reimplements ST's example `hw_ipcc.c` "one-for-one", and
`ble_hid_wb.c` calls itself a "deliberate translation" of the vendored layer. Their code is not moved
or adapted: the IPCC channel operations are written fresh from RM0434, the transport from AN5289. The
two files may be read only for the project choices listed above.

Forbidden to implementers: opening ST's `tl_mbox.c`, `shci.c`, `shci_tl.c`, `shci_tl_if.c`,
`stm_list.c`, `hci_tl*.c`, and the ST headers. Code from NuttX or embassy is not copied either: write
new code from the facts and cite the source (document section or file) in a comment.

The reviewer (the orchestrating session) is the only party that reads ST's headers, and only for
interface facts:
- **Numbers.** The BLE_Init option bits, LS-source bits, RX model, core version, opcodes, event and
  sub-event codes, packet type bytes and status codes are interface facts the reviewer extracts and
  hands over as plain numbers.
- **Golden bytes.** The reviewer compiles today's `ble_init_and_start()` values against the old
  headers on the host (scratchpad, from git history, never committed) and dumps the exact BLE_Init
  command bytes today's firmware sends; the host test pins the Swift encoder to them.
- **Interface check.** `sizeof`/`offsetof` of the reference table, each sub-table, the packet headers
  and the BLE_Init block, compared with the Swift constants.

**Facts sheet first, with a stop point.** Before any code, a builder writes
`docs/superpowers/notes/stm32wb-mailbox-facts.md` from the allowed sources only, each fact with its
citation, and lists every fact the sources leave open or disagree on. It then stops. The reviewer
checks the sheet against the headers and answers each open item with the fact alone (no code, no
quoted ST text). Implementation starts from the reviewed sheet.

Where NuttX or embassy describe an older CPU2 firmware, the v1.24.0 HCI Layer layout wins: the
BLE_Init parameter block has grown (for example `ble_core_version`, `Options_extension`,
`max_add_eatt_bearers`, `extra_data_buffer`, `extra_data_buffer_size`); take the full field list from
AN5289 Rev 18 section 8.6.5 and confirm it with the interface check.

## Design

### Files

New:
- `Sources/SMKCore/WbMailboxCodec.swift` — pure and host-tested: packet type bytes, system opcodes
  (BLE_Init 0xFC66, FLASH_EraseActivity 0xFC69, SetFlashActivityControl 0xFC73, and any other the port
  already sends), the C2 Ready event (event code and sub-event 0x9200), encoding of the packed
  little-endian BLE_Init parameter block from a Swift struct, command-complete / command-status parsing,
  and the table and packet layout constants (offsets and sizes). Exception to the six-lists rule: listed
  only in `ports/stm32wb/CMakeLists.txt`, like `NvmcWorkPlan.swift`; `Package.swift` globs it.
- `ports/stm32wb/WbMailbox.swift` — the transport layer: the reference table and its sub-tables (BLE,
  system, memory manager, traces, device info) and every shared buffer, as section-placed globals
  (`@section("MAPPING_TABLE")`, `"MB_MEM1"`, `"MB_MEM2"`, 4-byte aligned); the queue type (a circular
  doubly linked list whose 8-byte `next`/`prev` node header lives in shared RAM, written by both cores);
  table set-up, IPCC enable, BLE command and ACL send, event intake, system command send, and the
  memory-manager buffer release (a local pending queue, flushed through channel 4 now or, if CPU2 still
  holds that channel, from the TX-free interrupt). It replaces `HwIpcc.swift`, which is deleted: the
  IPCC channel operations (enable, mask/unmask, set/clear flags, the pre-boot channel reset) are
  written fresh from RM0434. The C-ABI `HW_IPCC_*` names go away, and `@c` stays only on the two IPCC
  interrupt vectors and the functions C or other files still call. The `rcc`/`pwr` register blocks
  `HwIpcc.swift` uses come from `ClockInit.swift` and stay there.
- `ports/stm32wb/WbShci.swift` — system commands: send, then wait at most 2 s for the response; on a
  timeout latch CPU2 as unresponsive and return status 0xFF (today's `SHCI_FUS_CMD_NOT_SUPPORTED`
  failure); once latched, never send another system command. Ready-event handling, BLE_Init with
  today's parameter values, FLASH_EraseActivity and SetFlashActivityControl (used by `FlashBackend.swift`).
- `ports/stm32wb/BleHidWb.swift` — replaces `platform/ble_hid_wb.c`: CPU2 boot sequence, the BTstack
  `hci_transport_t` (a verified Swift mirror, as `ports/nrf52840/BleHidSdc.swift` already does), the
  BTstack run-loop data source, the event FIFO between the IPCC interrupt and the main loop,
  `init_ble_hid()`, `smk_ble_poll()`, `hal_time_ms()`, `hal_cpu_*`, `smk_wb_cpu2_ready()`,
  `smk_wb_cpu2_unresponsive()`.
- `Tests/SMKCoreTests/WbMailboxCodecTests.swift`.

Deleted: every ST file in `ports/stm32wb/platform/` (`tl_mbox.c`, `shci.c`, `shci.h`, `shci_tl.c`,
`shci_tl.h`, `shci_tl_if.c`, `stm_list.c`, `stm_list.h`, `tl.h`, `mbox_def.h`, `hw.h`,
`stm32_wpan_common.h`, `hci_tl.c`, `hci_tl.h`, `hci_tl_if.c`), the stand-ins that existed only for them
(`tl_dbg_conf.h`, `utilities_common.h`, `ble_common.h`, `ble_const.h`), `platform/ble_hid_wb.c`,
`HwIpcc.swift`, and the
`BLE_DRIVER_CONTEXT` / `SYSTEM_DRIVER_CONTEXT` linker sections. `cortex_m_intrinsics.c` stays (PRIMASK,
SEV/WFE), and gains a DMB wrapper if Swift needs one.

### Shared memory access

CPU2 reads and writes the tables, queue nodes and packets concurrently, so every access to a field CPU2
may change goes through swift-mmio register views (volatile, the project rule), built at runtime
addresses: the section globals' addresses for the tables and queue heads, and the packet addresses CPU2
puts on our queues. Bulk payload copies (HCI packets into and out of buffers) may use plain `memcpy`,
because ownership passes through the IPCC channel flag; a DMB comes before every flag set and after
every flag read that hands a buffer over. Queue edits that the IPCC interrupt and the main loop can both
make run with PRIMASK off, as today.

### Behaviour that must not change

- Boot: LSE and RF wake-up clock, IPCC reset, tables and queues, IPCC enable, release CPU2 (C2BOOT),
  wait for the Ready event on the system event channel without blocking the main loop (USB keeps
  running), then BLE_Init with today's values, then BTstack sees the transport as ready. A BLE_Init
  timeout or rejection leaves BLE off and USB working, as today.
- Ownership of the ECC NMI, HSEM, flash semaphore logic in `FlashBackend.swift` is unchanged; only its
  system-command calls move to the Swift API.
- The reference table is the first thing in SRAM2A (0x20030000), since CPU2 finds it through the
  IPCCDBA option byte default.

### Size

Target: within +2 % of `6.4.2-bonds` (stm32wb 94096, so at most 95978 bytes of flash; today 95280).
If the rewrite lands above that, stop and report before recording a new baseline.

### Gate changes (`tools/build_all.sh`, `tools/poll_functions.txt`)

- stm32wb fails if any ST transport symbol is linked (`TL_Init`, `TL_Enable`, `shci_init`,
  `shci_send`, `LST_insert_tail`, `TL_MM_EvtDone`), and unless the reference table symbol is at
  `0x20030000`.
- Poll list: replace `stm32wb:shci_cmd_resp_wait` with the new bounded waits (system command response,
  and any other new hardware or shared-memory wait loop).

## Verification

- Host tests: every opcode and packet-type constant, the BLE_Init block encoding (exact bytes for
  today's values, length matching the v1.24.0 layout), command-complete and command-status parsing
  (including a truncated event), the Ready event, and the layout constants.
- Interface check (reviewer, scratchpad only): `sizeof`/`offsetof` of the reference table, each
  sub-table, the packet headers and the BLE_Init block from ST's old headers, against the Swift
  constants. Every mismatch is a bug.
- Gate: `--only stm32wb --check-polls`, `nm` shows no ST symbol, then a full gate run for the size
  row. Both follow the shared-memory lock rules in `~/.claude/CLAUDE.md`.
- Independent review of the transport against AN5289 section 14 (order of operations, channel use,
  buffer ownership).
- Hardware (later, added to follow-ups): on a NUCLEO-WB55RG with the HCI Layer extended firmware, BLE
  comes up, pairs, types, reconnects after reset; keymap COMMIT while disconnected; flash runs still
  take SEM7.

## Licence scope (decided 2026-12-24)

This removes the **ST** conflict only. BTstack's own licence (`~/btstack/LICENSE` clause 4: no
commercial use) is a separate restriction that GPL-3.0 does not allow, and it applies to stm32wb and
nrf52840dk alike (pico-sdk's bundled BTstack carries its own terms for Raspberry Pi chips; unchecked).
So docs say "ST conflict removed", never "stm32wb is distributable"; the BTstack question becomes its
own follow-up. Git history is left as is (user's decision): the deleting commit is an ordinary one,
and the docs note that earlier commits contain ST files.

## Docs

CLAUDE.md: the STM32WB sources table, the "vendored byte-identical" and "`hci_tl.c` is excluded"
notes, and the licence-conflict paragraph (ST conflict removed by the rewrite, build-only; BTstack
question open; earlier commits still hold ST files). `docs/superpowers/notes/follow-ups.md`: replace
the ST item under "Deferred by decision" with the BTstack question, add the hardware check. Memory file
`project_stm32wb_license_conflict.md`.

## Left to the builder

Names, how the code splits inside the listed files, how the codec's struct is shaped, and test layout.
