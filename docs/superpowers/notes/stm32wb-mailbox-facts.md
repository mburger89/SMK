# STM32WB CPU1/CPU2 mailbox: facts sheet

For the clean-room Swift mailbox layer (`docs/superpowers/specs/2026-12-24-stm32wb-mailbox-swift-design.md`).
Facts only, from documents and permissively licensed implementations. No ST source was read.
A fact missing here, or listed in section 9, is **not settled**: do not fill it from memory or from ST code.

## Sources and citation keys

| Key | Source |
|---|---|
| AN5289 | ST AN5289 Rev 18 (August 2024), st.com |
| AN5185 | ST AN5185 Rev 15 (April 2026), st.com. Its section 6 describes **FUS**, not the wireless stack |
| RM0434 | ST RM0434 Rev 16 (March 2026), st.com |
| NX | Apache NuttX (Apache-2.0) @ `5eaad9f1c107`, `arch/arm/src/stm32wb/`: `mbox.c`, `mbox.h`, `list.h`, `shci.h` stand for `stm32wb_mbox.c`, `stm32wb_mbox.h`, `stm32wb_mbox_list.h`, `stm32wb_mbox_shci.h` |
| EM | embassy (MIT) @ `8d6bfc1a2c7c`, `embassy-stm32-wpan/src/wb/` (`unsafe_linked_list.rs` not read) |

"CPU1" is the Cortex-M4 (our firmware), "CPU2" the Cortex-M0+ (ST's radio firmware). All multi-byte fields are little-endian.

## 1. Memory placement

| Fact | Source |
|---|---|
| SRAM2a is `0x20030000`-`0x20037FFF` (32 KB) | RM0434 memory map |
| CPU2 finds the reference table through option byte `IPCCDBA[13:0]`, a **double-word** (8-byte) offset into SRAM2: address = SRAM2a base + 8 x IPCCDBA | RM0434 §3.10.14 (`FLASH_IPCCBR`), IPCCDBA option byte description |
| With the unmodified option byte (0) the reference table is at `0x20030000` | AN5185 §1.2 (`IPCCDBA = 0x0000`, `@0x20030000`), §1.6; AN5289 §4.10; NX mbox.c (shared base = SRAM2a base) |
| The reference table is retained in SRAM2 | AN5185 Figure 3 |
| Every buffer handed to CPU2 must be in non-secure SRAM. If not, CPU2 loops forever and writes `0x3DE96F61` at SRAM2a base | AN5289 §4.8.2 |
| On a CPU2 hard fault it writes `0x1170FD0F`, PC, LR, SP at SRAM2a base + 0/4/8/12 | AN5289 §4.8.2 |
| Every table and buffer is 4-byte aligned | NX mbox.c (shared struct), EM tables.rs (`A4`) |

Linker grouping (section names are a project choice; this is EM's split, EM tables.rs):

- Reference table: its own section, first in SRAM2a (EM calls it `TL_REF_TABLE`; NX places it first in a struct at SRAM2a base).
- `MB_MEM1`: all sub-tables, the free-buffer queue head, the traces queue head, the BLE command buffer.
- `MB_MEM2`: command-status buffer, BLE event queue head, system event queue head, event pool, system command buffer, system spare event buffer, BLE spare event buffer, ACL data buffer.
- Local (CPU1-only) pending-release queue: ordinary RAM (EM sub/mm.rs, NX mbox.c).

## 2. Reference table and sub-tables

All entries are 32-bit pointers or `uint32_t`, packed with no gaps.

### Reference table (10 pointers, 40 bytes) — EM tables.rs, NX mbox.c (same order)

| Offset | Pointer to |
|---|---|
| 0x00 | device info table |
| 0x04 | BLE table |
| 0x08 | Thread table |
| 0x0C | system table |
| 0x10 | memory manager table |
| 0x14 | traces table |
| 0x18 | MAC 802.15.4 table |
| 0x1C | Zigbee table |
| 0x20 | LLD tests table |
| 0x24 | BLE LLD table |

AN5185 §1.6/§6.1 agrees for the entries it shows (offset 0 = device info, word 3 = system table).

### BLE table (16 bytes) — EM tables.rs, NX mbox.c

| Offset | Field |
|---|---|
| 0x00 | BLE command buffer |
| 0x04 | command-status buffer |
| 0x08 | BLE event queue head |
| 0x0C | HCI ACL data buffer |

The command and ACL buffers are used only in HCI-only mode the way this project uses it (AN5289 §14.2.2: ACL buffer "supported only in HCI mode").

### System table (8 bytes) — AN5185 Table 10, EM tables.rs, NX mbox.c

| Offset | Field |
|---|---|
| 0x00 | system command/response buffer |
| 0x04 | system event queue head |

### Memory manager table (28 bytes) — EM tables.rs, NX mbox.c

| Offset | Field |
|---|---|
| 0x00 | BLE spare event buffer |
| 0x04 | system spare event buffer |
| 0x08 | asynchronous event pool |
| 0x0C | event pool size in bytes (`uint32_t`) |
| 0x10 | free-buffer queue head |
| 0x14 | traces event pool |
| 0x18 | traces event pool size in bytes (`uint32_t`) |

The spare buffers let CPU2 report a BLE or system event when the pool is empty (AN5289 §14.2.2). EM sets traces pool pointer and size to 0; NX never sets them.

### Traces table (4 bytes) — EM tables.rs
`0x00`: traces queue head pointer. See open item O7.

### Tables this port does not use (EM tables.rs)
Thread: 4 pointers. MAC 802.15.4: 3. Zigbee: 3. LLD tests: 2. BLE LLD: 2. EM allocates all of them zero-filled and points the reference table at them; NX leaves those reference-table entries unset (open item O8).

### Device info table (written by CPU2; CPU1 only reserves it)

Wireless firmware layout, 32 bytes (EM tables.rs, NX mbox.c; see open item O9 for the size):

| Offset | Field |
|---|---|
| 0x00 | safe boot version |
| 0x04 | FUS version |
| 0x08 | FUS memory size |
| 0x0C | FUS info (AN5289 §4.10: reserved, 0) |
| 0x10 | wireless firmware version (major 31:24, minor 23:16, sub 15:8, branch 7:4, build 3:0) |
| 0x14 | wireless firmware memory size |
| 0x18 | info stack (low byte = stack type) |
| 0x1C | reserved |

Readable once the Ready event has arrived (AN5289 §4.10). When FUS is running instead, the first word is `0xA94656B9` and the layout differs (AN5185 Table 9, EM tables.rs).

## 3. Queues

| Fact | Source |
|---|---|
| A queue is a circular doubly linked list. Head and nodes have the same 8-byte header: `next` at offset 0, `prev` at offset 4 | NX list.h; EM mod.rs/cmd.rs (packet header = list node) |
| Empty: `head.next == head`. Initialise: `next = prev = head` | NX list.h |
| Insert at tail: new node's `prev` = old `head.prev`, new node's `next` = head; then old tail's `next` = node, then `head.prev` = node | NX list.h |
| Remove from head: take `head.next`; set its successor's `prev` to its `prev` (the head), and its predecessor's `next` to its `next`. NX also nulls the removed node's links | NX list.h |
| CPU1 initialises the BLE event, system event and free-buffer queue heads to empty before CPU2 starts | NX mbox.c (initialise), EM sub/{sys,ble,mm}.rs |
| Event queues (BLE, system): CPU2 appends and raises its channel flag. CPU1 removes all queued nodes, then clears the flag, which hands the list back to CPU2 | AN5289 §14.6.1 "polling mode"; NX mbox.c (RX handler) |
| Free-buffer queue: CPU1 may modify it only while its channel 4 flag (`C1TOC2SR.CH4F`) is 0. After pushing, CPU1 sets CH4S; CPU2 then owns the list until it clears the flag | AN5289 §14.6.1 note; NX mbox.c (eventfree, TX handler) |
| Order of buffers in the free queue does not matter between implementations: NX appends at tail, EM inserts at head | NX mbox.c, EM sub/mm.rs |
| A queue shared between the IPCC interrupt and thread code is edited with interrupts masked | NX mbox.c, EM sub/mm.rs |

## 4. Packets

Every mailbox packet starts with the 8-byte list header of section 3; the HCI bytes follow at offset 8.

| Packet | Offset 8 | 9.. | Source |
|---|---|---|---|
| Command (BLE and system) | type (1) | opcode (2), parameter length (1), parameters (up to 255, from offset 12) | EM cmd.rs; NX mbox.h; AN5185 §6.3 (same HCI shape) |
| Event | type (1) | event code (1), payload length (1), payload (up to 255, from offset 11) | EM evt.rs; NX mbox.h |
| ACL data | type (1) | handle with flags (2), data length (2), data (from offset 13) | EM cmd.rs; NX mbox.h |

| Fact | Source |
|---|---|
| Command packet maximum: 8 + 4 + 255 = 267 bytes (NX rounds buffers to 268) | EM cmd.rs, NX mbox.c |
| Event packet maximum: 8 + 3 + 255 = 266 bytes | EM evt.rs/tables.rs |
| ACL buffer: 8 + 5 + 251 = 264 bytes | EM tables.rs, NX mbox.c |
| Command-status buffer: at least 8 + 3 + 4 = 15 bytes (EM); NX uses 16 | EM tables.rs, NX mbox.c |
| Spare event buffers hold a maximum event packet (266; NX 268) | EM tables.rs, NX mbox.c |

Packet type bytes (EM consts.rs; NX mbox.h for those marked *):

| Value | Type |
|---|---|
| 0x01* | BLE (HCI) command |
| 0x02* | HCI ACL data |
| 0x04* | BLE (HCI) event |
| 0x10* | system command (also AN5185 Table 11) |
| 0x11 | system response (also AN5185 Table 11) |
| 0x12* | system event (also AN5185 Table 11) |
| 0x40 | application trace |
| 0x41 | wireless-stack trace |

NX's `0xE0` "system ack" is a value NuttX invents for itself; it is not on the wire (NX mbox.c).

## 5. IPCC

### Registers (RM0434 §9.4; base `0x58000C00`, RM0434 memory map; word access only)

| Offset | Register | Bits | Reset |
|---|---|---|---|
| 0x00 | C1CR | bit 0 RXOIE (RX-occupied interrupt enable), bit 16 TXFIE (TX-free interrupt enable) | 0 |
| 0x04 | C1MR | bits 5:0 CH6..CH1 OM (1 = RX-occupied masked), bits 21:16 CH6..CH1 FM (1 = TX-free masked) | 0xFFFFFFFF |
| 0x08 | C1SCR (write; reads 0) | bits 5:0 CHnC: clear CPU2→CPU1 flag (in C2TOC1SR); bits 21:16 CHnS: set CPU1→CPU2 flag (in C1TOC2SR) | 0 |
| 0x0C | C1TOC2SR (read-only) | bits 5:0 CHnF: 1 = occupied | 0 |
| 0x10 / 0x14 / 0x18 | C2CR / C2MR / C2SCR | CPU2's mirror of C1CR / C1MR / C1SCR | |
| 0x1C | C2TOC1SR (read-only) | bits 5:0 CHnF: 1 = occupied | 0 |

Channel n is bit n-1 (CHnOM, CHnC, CHnF) or bit n+15 (CHnFM, CHnS).

| Fact | Source |
|---|---|
| Flag 0 = channel free, sender may write the data; flag 1 = occupied, receiver owns the data | RM0434 §9.3 |
| TX-free interrupt is level-like: it is asserted whenever an unmasked TX channel is free, so unmask FM only while waiting for that channel, and mask it in the handler | RM0434 §9.3.2, §9.3.4 |
| RX handler sequence: check flag, (mask OM,) read data, write CHnC, (unmask) | RM0434 §9.3.2 Figure 27 |
| Half-duplex: the receiver does not clear the flag on reading a command; it writes the response into the same memory and then clears the flag, which gives the sender the TX-free interrupt | RM0434 §9.3.3 |
| Clock enable: `RCC_AHB3ENR` (RCC base `0x58000000` + `0x050`) bit 20 `IPCCEN` for CPU1; `RCC_C2AHB3ENR` (+ `0x150`) bit 20 for CPU2 | RM0434 §6.4.19, §6.4.37 |
| Peripheral reset: `RCC_AHB3RSTR` (+ `0x030`) bit 20 `IPCCRST` | RM0434 §6.4.12 |
| NVIC: IPCC_C1_RX = IRQ 44, IPCC_C1_TX = IRQ 45 | RM0434 NVIC vector table |

### Channels and interrupts

Numbers and directions: EM channels.rs and NX mbox.h agree. AN5185 §6.2 confirms channel 2 (system) and channel 4 for FUS.

| Ch | CPU1 → CPU2 (C1TOC2 flag) | CPU2 → CPU1 (C2TOC1 flag) |
|---|---|---|
| 1 | BLE command | BLE event |
| 2 | system command / response (half-duplex) | system event |
| 4 | memory manager: buffer release | traces |
| 6 | HCI ACL data | (see open item O10) |

| Signal | CPU1 learns by | Source |
|---|---|---|
| BLE event posted | RX occupied, ch1 | NX mbox.c, AN5289 §14.6.1 pattern |
| System event posted | RX occupied, ch2 | AN5289 §14.6.1, NX |
| Traces posted | RX occupied, ch4 | EM channels.rs |
| System command response ready | **TX free**, ch2 (CPU2 clears `C1TOC2SR.CH2F` after writing the response) | AN5289 §14.6.1; NX mbox.c |
| BLE command taken | TX free, ch1 (flow only; the HCI response itself is a BLE event) | NX mbox.c; AN5289 §14.2.2 |
| ACL data acknowledged | TX free, ch6 | NX mbox.c (see O10) |
| Release channel free again | TX free, ch4 | NX mbox.c |

## 6. Flows

### CPU2 boot

| Step | Fact | Source |
|---|---|---|
| 1 | Set up the reference table and shared tables (TL_Init) | AN5289 §14.1 Figure 64, §14.2.2 |
| 2 | Set up the system channel: command buffer, system event queue | same |
| 3 | Set up the memory manager channel: spare buffers, event pool, traces pool | same |
| 4 | Enable the transport and start CPU2 (TL_Enable). This comes last | AN5289 §14.2.2 |
| — | CPU2 does not run after reset until CPU1 sets `C2BOOT`: `PWR_CR4` (PWR base `0x58000400` + `0x00C`) bit 15 | RM0434 §2.4, §5.3, §5.6.4; AN5185 §1.3 |
| — | NX enables both IPCC interrupts, sets RXOIE and TXFIE, unmasks system event RX (ch2), then enables IPCC and boots CPU2. It unmasks BLE event RX (ch1) after sending BLE_Init | NX mbox.c |
| 5 | CPU2 reports the Ready system event; no system command may be sent before it | AN5289 §14.1; EM mod.rs |
| — | CPU2 sends Ready once per CPU2 start; a CPU1 reset that leaves CPU2 running gets none | AN5289 §14.6.1 (SHCI_C2_Reinit) |
| 6 | Set up the BLE channel (BLE table), then send BLE_Init on the system channel; BLE commands go on ch1 afterwards | AN5289 §14.1 Figure 66 (NX and EM fill the BLE table before boot) |

EXTI line 41 (CPU1 SEV to CPU2, "C1SEV") registers, if needed (open item O11): EXTI base `0x58000800`; `RTSR2` +0x020 bit 9; `C2IMR2` +0x0D0 bit 9; `C2EMR2` +0x0D4 bit 9 (RM0434 §16.6.5, §16.6.14, §16.6.16). AN5289 §14.6.1 mentions line 41 only for `SHCI_C2_Reinit`, where **CPU2** enables its rising edge and waits for CPU1's event.

### System command round trip

| Fact | Source |
|---|---|
| Only one system command may be outstanding; send the next only after the previous response | AN5289 §14.2.2 |
| Write type `0x10`, opcode, length, parameters at offset 8 of the system command buffer, then set CH2S | EM sub/sys.rs, cmd.rs; AN5289 §14.6.1 |
| The response overwrites the command in the same buffer; its arrival is CH2F going back to 0 | AN5185 Table 10; AN5289 §14.6.1 |
| Where in the buffer the response starts is not settled: open item O3 | |
| CPU2 answers every command within 1 s | AN5289 §14.2 |

### BLE command

| Fact | Source |
|---|---|
| Write type `0x01` command at offset 8 of the BLE command buffer, set CH1S | EM sub/ble.rs, NX mbox.c |
| The response (command complete / status) arrives as an event through the ch1 path; honour HCI Num_HCI_Command_Packets before the next command | AN5289 §14.2.2 |
| ACL data may be sent while a BLE command is pending; they share nothing | AN5289 §14.2.2 |

### ACL send

| Fact | Source |
|---|---|
| Write type `0x02` packet at offset 8 of the ACL buffer, set CH6S | EM cmd.rs, NX mbox.c |
| Do not send the next ACL packet before the acknowledge | AN5289 §14.2.2 |
| Acknowledge = CH6F cleared by CPU2 (TX free, ch6) | NX mbox.c (see O10) |

### Event intake (BLE ch1, system ch2)

1. RX occupied on the channel. 2. Remove every node from that queue (to a local queue). 3. Write CHnC. 4. Handle each event outside the interrupt. 5. Release it (below). Source: NX mbox.c, AN5289 §14.6.1, §14.2.2.

Incoming HCI ACL data arrives on the BLE event queue as a type `0x02` packet (NX mbox.h event union and RX path; but see O10).

### Buffer release

| Fact | Source |
|---|---|
| Every asynchronous buffer must be given back to CPU2 (including spare-buffer ones; the released address is the packet's list header) | AN5289 §14.6.1 note, §14.2.2; NX, EM |
| Release every system event, and every BLE event "that is not a BLE command response". For command responses see O5 | AN5289 §14.2.2 |
| If CH4F is 0: push onto the shared free queue, set CH4S | AN5289 §14.6.1 note; NX mbox.c |
| If CH4F is 1 (busy): keep the buffer in a local queue, unmask CH4FM; on the TX-free interrupt move all local buffers to the shared queue, set CH4S, mask CH4FM | NX mbox.c |

## 7. System commands and events

Opcodes are vendor-specific: OGF `0x3F`, `(0x3F << 10) | OCF` (NX shci.h, AN5185 §6.3).

| Command | Opcode | Source |
|---|---|---|
| BLE_Init | `0xFC66` | AN5289 Table 34, NX shci.h |
| FLASH_EraseActivity | `0xFC69` | AN5289 Table 34, NX |
| Reinit | `0xFC6F` | AN5289 Table 34, NX |
| SetFlashActivityControl | `0xFC73` | AN5289 Table 34, NX |

| Fact | Source |
|---|---|
| BLE_Init must be sent before any ACI command | AN5289 Table 34 |
| Without SetFlashActivityControl, CPU2 protects its timing with `PESD`; the command selects PESD or semaphore 7 | AN5289 §4.7.1, Table 34 |
| EraseActivity(ON) before the first erase, (OFF) after the last; not needed per sector | AN5289 §4.7.1 |

Parameter values of the last two commands: open item O6.

### Ready event (system channel, ch2)

| Offset in packet | Value | Source |
|---|---|---|
| 8 | type `0x12` | EM consts.rs, NX mbox.h |
| 9 | event code `0xFF` (vendor specific) | NX shci.h, AN5185 §6.3 |
| 10 | payload length (3) | AN5185 Table 12 |
| 11-12 | sub-event `0x9200` (bytes `00 92`) | AN5289 Table 35, NX shci.h |
| 13 | `0x00` wireless stack running, `0x01` FUS running, `0x02` software error | AN5185 Table 12 (FUS doc; EM mod.rs `wait_ready` requires "wireless firmware running") |

Other system events (AN5289 Table 35): `0x9201` error, `0x9202` BLE NVM in SRAM updated, `0x9203` Thread NVM, `0x9204`/`0x9205` CPU2 flash write start/end, `0x9206`/`0x9207` erase start/end. They must be released like any event.

### Command complete / command status

| Event | Layout after the event header (`code`, `length`) | Source |
|---|---|---|
| Command complete, code `0x0E` | num HCI command packets (1), opcode (2), status (1), return parameters. Length >= 4 for a system command | AN5185 Figure 6, §6.3.4; EM evt.rs, consts.rs |
| Command status, code `0x0F` | status (1), num HCI command packets (1), opcode (2) | EM evt.rs, consts.rs |

So in a system response whose type byte is at position P: event code P+1, length P+2, num P+3, opcode P+4..P+5, status P+6. FUS sets num to `0xFF` (AN5185 §6.3.4). Status `0x00` = success (AN5185 Table 14, FUS; HCI convention).

## 8. BLE_Init parameter block

Field order from AN5289 Rev 18 §8.6.5; **widths only from NX shci.h** (AN5289 gives no widths except "8-bit" for options). Packed, no padding, little-endian. Read open item O1 before using this table.

| # | Offset | Size | Field (AN5289 name, `CFG_BLE_` dropped) | Notes |
|---|---|---|---|---|
| 1 | 0 | 4 | BLE buffer address | not used, 0 (AN5289, NX) |
| 2 | 4 | 4 | BLE buffer size | not used, 0 |
| 3 | 8 | 2 | NUM_GATT_ATTRIBUTES | |
| 4 | 10 | 2 | NUM_GATT_SERVICES | |
| 5 | 12 | 2 | ATT_VALUE_ARRAY_SIZE | |
| 6 | 14 | 1 | NUM_LINK | 1-8 |
| 7 | 15 | 1 | DATA_LENGTH_EXTENSION | 0/1 |
| 8 | 16 | 1 | PREPARE_WRITE_LIST_SIZE | |
| 9 | 17 | 1 | MBLOCK_COUNT | |
| 10 | 18 | 2 | MAX_ATT_MTU | 23-512 |
| 11 | 20 | 2 | SLAVE_SCA | ppm, 0-500 |
| 12 | 22 | 1 | MASTER_SCA | 0-7 range code |
| 13 | 23 | 1 | LSE_SOURCE | see O2 |
| 14 | 24 | 4 | MAX_CONN_EVENT_LENGTH | units of 625/256 µs |
| 15 | 28 | 2 | HSE_STARTUP_TIME | units of 625/256 µs, 0x148-0x334 |
| 16 | 30 | 1 | VITERBI_MODE | see O2 |
| 17 | 31 | 1 | OPTIONS | bits below |
| 18 | 32 | 1 | literal 0 (NX: hardware version, unused) | |
| 19 | 33 | 1 | MAX_COC_INITIATOR_NBR | |
| 20 | 34 | 1 | MIN_TX_POWER | signed dBm |
| 21 | 35 | 1 | MAX_TX_POWER | signed dBm |
| 22 | 36 | 1 | RX model config | **NX only**, not in AN5289; bit 0: 0 legacy, 1 improved AGC RSSI |

Size: 36 bytes for AN5289's 21 fields, 37 with NX's RX model. Command parameters start at packet offset 12; the AN5289 listing leaves the 8-byte packet header unused (zero).

OPTIONS bits (AN5289 §8.6.5; NX shci.h agrees for bits 0, 1, 2, 4, 7):
bit 0: 1 = LL only, 0 = LL + host. bit 1: 1 = no Service Changed characteristic. bit 2: 1 = device name read-only. bit 3: 1 = extended advertising. bit 4: 1 = channel selection algorithm #2. bits 5-6: 0. bit 7: 1 = LE power class 1.

## 9. Open items

| # | Question | What the sources say |
|---|---|---|
| **O1** | **The full BLE_Init field list for the v1.24.0 HCI Layer firmware** | AN5289 Rev 18 §8.6.5 lists only the 21 fields above. It does **not** contain `rx_model_config`, `ble_core_version`, `Options_extension`, `max_add_eatt_bearers`, `extra_data_buffer` or `extra_data_buffer_size`, although the spec expects the last five from that section. NX adds only `rx_model_config`. EM takes its struct from an external crate outside the allowed sources. Order, widths, values and total length past field 21 are unknown here. The reviewer must supply them (golden bytes + sizeof check) |
| O2 | Meaning of LSE_SOURCE and VITERBI_MODE values | LSE_SOURCE: AN5289: 0 = LSE crystal, 1 = LSI RC; NX: 0 = LSE, 1 = HSE. VITERBI: AN5289: 0 = enabled, 1 = disabled; NX names it `viterbi_enable` |
| O3 | Offset of a system command response in the buffer | NX: at the start of the buffer, no list header (offset 0) — but NX never really reads it (it passes a wrong address and overwrites the type byte). EM: FUS writes at offset 0, the wireless stack "may" write it at offset 8; EM zeroes the 8 header bytes before sending and accepts whichever of offset 0 or 8 has type `0x11`. AN5185: "the response overwrites the command" |
| O4 | Length byte of BLE_Init | Should be the parameter block size (HCI rule, AN5185 §6.3). NX sends `sizeof` of the 3-byte HCI header instead, which looks like a bug |
| O5 | Releasing BLE command complete / status events | AN5289 §14.2.2: do not release command responses. EM: skips release when the event code is `0x0E` or `0x0F`. NX: releases every event. Also unstated: which responses CPU2 writes into the command-status buffer and which come from the pool, and whether a CS-buffer event is linked into the event queue. (If skipping by code, test the type byte is `0x04` first: in an ACL packet the same byte position is part of the handle) |
| O6 | Parameter encoding of FLASH_EraseActivity (ON/OFF) and SetFlashActivityControl (PESD/SEM7); their response status values | Not numeric in any allowed source. Take from the project's existing values / reviewer |
| O7 | Traces: must the traces table point at an initialised queue, is a traces pool required, and must ch4 RX be serviced | AN5289 §14.2.2 says the user allocates a traces pool. EM: pool pointer/size 0, traces table zeroed (queue pointer never set), ch4 not read. NX: traces pointer and pool fields never set. The spec wants the table initialised: an initialised empty queue head plus ch4 drop is the safe superset, not proven required |
| O8 | Which reference-table entries CPU2 requires to be valid | EM points all 10 at zeroed tables; NX sets only device info, BLE, system, memory manager |
| O9 | Device info table size to reserve | 28 bytes (AN5289 §4.10, seven words) vs 32 (NX, EM: extra reserved word). FUS layout is larger: AN5185 §6.1.1 says 42 bytes (its Table 9 rows add up to 32); EM's FUS struct is 50 bytes. Reserving the largest is harmless |
| O10 | ACL acknowledge and ch6 receive direction | AN5289 only says "IoBusAclDataTxAck in IPCC interrupt context". NX: TX free on ch6, and receives ACL through the BLE event queue. EM: its `acl_write` sends on ch6, but it also has a path that waits for **RX** occupied on ch6 and reads the ACL buffer, clearing CPU2's ch6 flag to release it. Which the HCI Layer firmware uses for the ack and for incoming ACL is unconfirmed |
| O11 | CPU1 steps needed besides C2BOOT: CPU2's IPCC clock, EXTI line 41, SEV | The spec expects AN5289 to state these; Rev 18 does **not**. It mentions line 41 only under `SHCI_C2_Reinit` (CPU2 enables it). RM0434 gives the registers but no required sequence. NX's mbox files and EM's `wb/` do not show it (their IPCC drivers are outside the allowed set). Also no allowed source says who sets `C2AHB3ENR.IPCCEN` |
| O12 | Recommended order of IPCC mask/enable vs C2BOOT, and clearing stale flags before boot | NX order is in section 6; AN5289 says only "TL_Enable starts CPU2". No source states a pre-boot channel clear; CPU1 can clear only CPU2→CPU1 flags via C1SCR (RM0434), or reset the block with IPCCRST |
| O13 | Ready payload byte and command response type `0x11` on the wireless stack | Stated for FUS (AN5185); EM applies the same to the wireless stack; AN5289 gives only the sub-event code |
| O14 | Older-firmware descriptions | NX and AN5185 do not say which CPU2 version they match. Treat sizes (buffers, BLE_Init) from them as possibly older than v1.24.0 |

## 10. Reviewer answers (Task 2, 2026-12-24)

Checked by the orchestrating session against the interface (struct sizes and offsets built for
Cortex-M4, constant values) and this project's own choices. Facts only. Everything in sections 1-8 not
contradicted here was confirmed.

### Confirmed sizes (bytes)

Reference table 40, device info table 32 (reserve 32), BLE table 16, system table 8, memory manager
table 28, traces table 4. Command packet 267 (header 8 + type 1 + opcode 2 + length 1 + 255).
Command-complete payload: num (1), opcode (2), status at payload offset 3. Command-status payload:
status (1), num (1), opcode (2).

### Open items

| # | Answer |
|---|---|
| O1 | BLE_Init parameter block is **55 bytes**, packed. Fields 1-22 as in section 8 (field 18 is "hardware version", write 0; field 22 `rx_model_config` is real, 1 byte at offset 36), then: 37 `max_adv_set_nbr` u8; 38 `max_adv_data_len` u16; 40 `tx_path_compens` i16; 42 `rx_path_compens` i16; 44 `ble_core_version` u8; 45 `options_extension` u8; 46 `max_add_eatt_bearers` u8; 47 `extra_data_buffer` u32 (address, unaligned); 51 `extra_data_buffer_size` u32. Length byte = 55 (0x37) |
| O2 | LS source byte: bit 0 calibration (0 = none), bit 1 device kind (0 = other than STM32WB5M module), bit 2 clock (0 = LSE, 1 = HSE/1024). Viterbi byte: 1 = enabled |
| O3 | The system response is written at **offset 0** of the system command buffer, with no list header: offset 0 type (do not check its value), 1 event code `0x0E`, 2 length, 3 num, 4-5 opcode, 6 status |
| O4 | Length byte = parameter block size (55 for BLE_Init, 1 for the two flash commands) |
| O5 | Do **not** release BLE events of type `0x04` with event code `0x0E` or `0x0F` (AN5289 §14.2.2; matches embassy). Release every other BLE event, every incoming ACL packet (type `0x02`) and every system event. Note: today's `ble_hid_wb.c` releases all of them; this is a deliberate change, listed as a hardware check. **Superseded in the code (final review, 2026-12-24):** release is decided by address: the BLE command and command-status buffers are never released, every pool or spare buffer is (including a CC/CS that sits in one), so the pool cannot leak; also a hardware check |
| O6 | FLASH_EraseActivity: one byte, 1 = ON, 0 = OFF. SetFlashActivityControl: one byte, 0 = PESD, 1 = SEM7. Status 0 = success |
| O7 | Traces queue head initialised empty and pointed to by the traces table; traces pool pointer and size 0; ch4 RX left masked (today's behaviour) |
| O8 | Point all 10 reference-table entries at tables this side owns; zero every unused table explicitly (the sections are NOLOAD). Unused table sizes to reserve: Thread 16, MAC 12, Zigbee 12, LLD tests 8, BLE LLD 8 |
| O9 | 32 bytes |
| O10 | ACL acknowledge = **TX free on ch6** (set CH6S, unmask ch6 TX-free; in the TX interrupt mask it and report the ack). Incoming ACL arrives on the BLE event queue as a type `0x02` packet; ch6 RX is not used |
| O11 | CPU1 does all of these, in this order, as the last boot step: set `RCC_C2AHB3ENR.IPCCEN` (bit 20); set EXTI `RTSR2` bit 9 (line 41); set EXTI `C2EMR2` bit 9; `SEV`, then `WFE` (consumes CPU1's own event flag); set `PWR_CR4.C2BOOT` |
| O12 | Before any table set-up: IPCC clock on (`RCC_AHB3ENR.IPCCEN`, read back), write `C1SCR = 0x3F` and `C2SCR = 0x3F`, `C1MR = 0x003F003F` and `C2MR = 0x003F003F`. Then tables; then `C1CR` RXOIE and TXFIE, NVIC 44 and 45 enabled; unmask ch2 RX (system events); memory manager table and free queue; the boot step (O11); then the BLE table, BLE event queue and command-status buffer, and unmask ch1 RX. System command: write, set CH2S, unmask ch2 TX-free; the TX interrupt masks it and marks the response ready. Memory-manager release: section 6, with the TX interrupt masking ch4 TX-free, flushing, and setting CH4S. BLE command: write, set CH1S; no ch1 TX-free wait (HCI flow control covers it). The RX interrupt serves ch2 before ch1, one channel per entry, and clears that channel's flag after draining its queue |
| O13 | Ready: check only the sub-event code `0x9200` (today's behaviour); the payload byte is not checked, and the response type byte is not checked |
| O14 | The sizes above are the v1.24.0 ones |

### Buffers (this project's sizes, unchanged from today)

| Buffer | Section | Size |
|---|---|---|
| BLE command buffer | MB_MEM1 | 267 |
| command-status buffer | MB_MEM2 | 15 |
| event pool | MB_MEM2 | 1340 (5 x 4 x 67: queue length 5, four 4-byte words each, 67 words per 266-byte frame rounded up) |
| system command buffer | MB_MEM2 | 267 |
| system spare event buffer | MB_MEM2 | 266 |
| BLE spare event buffer | MB_MEM2 | 266 |
| ACL buffer | MB_MEM2 | 264 |
| queue heads (BLE event, system event, free, traces) | MB_MEM1 | 8 each |

Every one 4-byte aligned; the reference table alone in `MAPPING_TABLE`.

## 11. Numbers and golden bytes (this project's BLE_Init values)

Values (from `ble_init_and_start()` today): buffer address 0, buffer size 0, GATT attributes 0, GATT
services 0, attribute value array 0, links 1, data length extension 1, prepare write list 0x3A, mblock
count 0x79, ATT MTU 156, peripheral SCA 500, central SCA 0, LS source 0, max connection event length
0xFFFFFFFF, HSE startup 0x148, Viterbi 1, options 0x01 (LL only; every other bit 0), hardware version 0,
max CoC initiators 32, min TX power -40, max TX power 6, RX model 0, max advertising sets 3, max
advertising data length 1650, TX path compensation 0, RX path compensation 0, core version 13 (5.4),
options extension 0, extra EATT bearers 4, extra data buffer 0, its size 0.

Parameter block, 55 bytes (hex):

```
00 00 00 00 00 00 00 00 00 00 00 00 00 00 01 01
3a 79 9c 00 f4 01 00 00 ff ff ff ff 48 01 01 01
00 20 d8 06 00 03 72 06 00 00 00 00 0d 00 04 00
00 00 00 00 00 00 00
```

On the wire (system command buffer offset 8): `10 66 fc 37` then the 55 bytes.
