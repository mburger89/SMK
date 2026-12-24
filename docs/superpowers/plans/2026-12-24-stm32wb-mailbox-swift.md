# STM32WB Mailbox in Swift — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace every ST-licensed or ST-derived file in `ports/stm32wb/` with this project's own Swift, keeping today's behaviour.

**Architecture:** Pure, host-tested logic (packet codec, shared-memory queue algorithm, system-command client with its 2 s latch, CPU2 boot state machine) lives in two new SMKCore files listed only in the stm32wb build. Three new port files supply the hardware side: `WbMailbox.swift` (IPCC registers, shared tables and buffers, queues over volatile memory), `WbShci.swift` (system commands), `BleHidWb.swift` (CPU2 boot and the BTstack transport). A switch-over task deletes the ST files, `ble_hid_wb.c` and `HwIpcc.swift`, and wires the build and the gate.

**Tech Stack:** Embedded Swift 6.4.2 (armv7em), swift-mmio 0.1.1, BTstack, CMake/Ninja, Swift Testing on the host.

**Spec:** `docs/superpowers/specs/2026-12-24-stm32wb-mailbox-swift-design.md` (read it first; its "Fact sources (clean-room rule)" section binds every task).

## Global Constraints

- Clean room: never open ST's `tl_mbox.c`, `shci.c`, `shci_tl.c`, `shci_tl_if.c`, `stm_list.c`, `hci_tl*.c`, or any ST header (`tl.h`, `mbox_def.h`, `shci.h`, `shci_tl.h`, `stm_list.h`, `hw.h`, `stm32_wpan_common.h`, `hci_tl.h`). Do not copy or adapt the code of `ports/stm32wb/HwIpcc.swift` or `ports/stm32wb/platform/ble_hid_wb.c`; read them only for project choices (boot order, timeouts, latch semantics, parameter values, linker placement).
- Allowed fact sources: AN5289 Rev 18, AN5185 Rev 15, RM0434, Apache NuttX `arch/arm/src/stm32wb/stm32wb_mbox*` (Apache-2.0), embassy `embassy-stm32-wpan/src/wb/` (MIT; not `unsafe_linked_list.rs`). Write new code from facts; cite the source (document section or file) in a comment. Copy no code from NuttX or embassy.
- Every value comes from `docs/superpowers/notes/stm32wb-mailbox-facts.md` once Task 2 has reviewed it. A fact missing there: stop and report, do not guess.
- MMIO and every shared-memory field CPU2 can change: swift-mmio volatile access only, never `.pointee` (CLAUDE.md, "MMIO goes through swift-mmio").
- No Swift `String` on the shipped path; byte literals only (CLAUDE.md, "Size conventions").
- Prefer Swift; C only where Swift cannot express it (`cortex_m_intrinsics.c`).
- System-command wait: 2000 ms; on timeout latch CPU2 unresponsive permanently, return status `0xFF`, never send another system command.
- Size: stm32wb flash at most 95978 bytes (+2 % over `6.4.2-bonds` 94096). Over that: stop and report.
- Heavy jobs (the gate): only the orchestrating session runs `tools/build_all.sh`; implementers stop and ask for it. Host tests run with `SMK_HOST_TESTS_ONLY=1 swift test --jobs 2`.
- Clean up: delete any scratch file, clone or build dir you made. Never touch `build*/` dirs you did not create.
- Commit trailers, exactly:
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`
  `Claude-Session: https://claude.ai/code/session_0195iKYma5UmwZRZk5jWumPv`
- Docs say "ST conflict removed", never "stm32wb is distributable"; BTstack's no-commercial-use clause stays an open question.

## Review Focus

1. **CPU2 never sends Ready** (no or wrong CPU2 firmware): the main loop, USB HID and the keymap store keep running, BLE stays off, nothing blocks. Pinned by `bootStaysWaitingWithoutReady` (Task 3).
2. **A system command times out** (CPU2 hung mid-flash-run): later commands return `0xFF` without touching the mailbox, so `FlashBackend` refuses its runs. Pinned by `timeoutLatchesAndBlocksLaterCommands` (Task 3).
3. **A burst of events while the main loop is busy:** none lost, delivered in order, every buffer handed back even when the release channel is busy. Pinned by `queueKeepsOrderUnderInterleavedInsertAndRemove` and `spliceMovesAllNodesInOrder` (Task 3), plus the release path review in Task 4.
4. **An event whose length byte overruns its buffer** (garbage from CPU2): parsing rejects it and nothing is copied out of bounds into BTstack. Pinned by `eventLengthBeyondBufferIsRejected` (Task 3).
5. **CPU1 reset while CPU2 kept running** (debugger, watchdog): channels are reset before tables are rebuilt, as today. Pinned by the reset order in Task 4 and the boot-order review in Task 7.

---

### Task 1: Facts sheet (research; ends at a stop point)

**Files:**
- Create: `docs/superpowers/notes/stm32wb-mailbox-facts.md`

**Interfaces:**
- Produces: the sheet every later task reads. Sections, each fact with a citation:
  1. Memory placement: reference table address (SRAM2A base, IPCCDBA default), which object goes in `MAPPING_TABLE` / `MB_MEM1` / `MB_MEM2`, alignment.
  2. Reference table and each sub-table (device info, BLE, system, memory manager, traces; any others CPU2 requires to be valid): field order, field sizes, total size.
  3. Queue node: header layout (`next`, `prev`), empty-queue condition, insert-at-tail and remove-from-head semantics, who may touch which queue when.
  4. Packets: command packet and event packet layouts (header, type byte, opcode/code, length, payload offsets), ACL packet layout, packet type bytes.
  5. IPCC: register map (base, offsets, bit meanings from RM0434), channel numbers and direction for system command/response, system event, BLE command, BLE event, ACL data and its acknowledge, memory-manager buffer release, traces; which interrupt (RX occupied or TX free) signals each.
  6. Flows: CPU2 boot order (including the IPCC clock for CPU2, EXTI line 41 wake and the C2BOOT release, as AN5289 states them), system command round trip (where the response lands, how its arrival is signalled), BLE command, ACL send and acknowledge, event intake, buffer release including the channel-busy case.
  7. System commands: opcodes for BLE_Init, FLASH_EraseActivity, SetFlashActivityControl, the Ready event (event code, sub-event code), command-complete layout and status position.
  8. BLE_Init parameter block: every field in order with its size, for the v1.24.0 HCI Layer firmware (AN5289 Rev 18 §8.6.5), packed, little-endian.
  9. **Open items:** every fact the sources leave open, disagree on, or describe only for older firmware.

- [ ] **Step 1: Read the allowed sources** (Global Constraints). Fetch the two app notes from st.com and the NuttX/embassy files from GitHub into `/private/tmp/claude-501/s/776386237852/scratchpad/facts/`; nothing else.
- [ ] **Step 2: Write the sheet**, sections 1-9 above, one citation per fact (`AN5289 §14.2`, `nuttx stm32wb_mbox.h`, `embassy src/wb/tables.rs`). Record values, not code.
- [ ] **Step 3: Delete** the scratchpad `facts/` folder.
- [ ] **Step 4: Commit**

```bash
git add docs/superpowers/notes/stm32wb-mailbox-facts.md
git commit -m "notes: STM32WB mailbox facts sheet (clean-room sources)"
```

- [ ] **Step 5: STOP.** Report the open items. Do not start Task 3.

### Task 2: Reviewer checkpoint (orchestrating session only)

**Files:**
- Modify: `docs/superpowers/notes/stm32wb-mailbox-facts.md`

**Interfaces:**
- Produces: a reviewed sheet with every open item answered by a bare fact; section 10 "Numbers" (BLE_Init option bits, LS-source bits, RX model, core version, status codes, today's parameter values from `ble_init_and_start()`); section 11 "Golden bytes" (the exact BLE_Init command bytes today's firmware sends, as a hex list).

- [ ] **Step 1:** In the scratchpad, compile a host C file against the old ST headers (from git, never committed) that prints `sizeof`/`offsetof` for every struct in sections 2, 4 and 8, and the BLE_Init packet built with today's values byte by byte.
- [ ] **Step 2:** Compare with the sheet; correct mismatches and answer open items, facts only, no quoted ST text.
- [ ] **Step 3:** Delete the scratchpad files. Commit `notes: review STM32WB mailbox facts`.

### Task 3: Host-tested core (codec, queue, system-command client, boot sequencer)

**Files:**
- Create: `Sources/SMKCore/WbMailboxCodec.swift`
- Create: `Sources/SMKCore/WbMailboxLogic.swift`
- Test: `Tests/SMKCoreTests/WbMailboxCodecTests.swift`
- Test: `Tests/SMKCoreTests/WbMailboxLogicTests.swift`

**Interfaces:**
- Produces (`WbMailboxCodec.swift`):
  - `enum WbPacketType` with `static let` `UInt8` constants `bleCommand`, `aclData`, `bleEvent`, `systemCommand`, `systemResponse`, `systemEvent` (sheet §4).
  - `enum WbSystemOpcode` with `UInt16` `bleInit`, `flashEraseActivity`, `setFlashActivityControl`; `enum WbSystemEvent` with `ready` sub-event code and the system event code (sheet §7).
  - `enum WbLayout`: every offset and size in sheet §2 and §4 as `static let Int` (for example `refTableSize`, `refTableBleTableOffset`, `queueNodeSize = 8`, `commandPacketOpcodeOffset`, `eventPacketLengthOffset`, …). Names are the builder's; one constant per sheet entry.
  - `struct WbBleInitParams` (one stored property per sheet §8 field, exact widths) with `static let smkDefaults` (sheet §10 values) and `static let encodedLength: Int`, and `func encode(into buffer: UnsafeMutableRawBufferPointer) -> Int` (bytes written, packed, little-endian; returns 0 if the buffer is too small).
  - `func wbParseCommandComplete(_ event: UnsafeRawBufferPointer) -> (opcode: UInt16, status: UInt8)?` and `func wbIsReadyEvent(_ event: UnsafeRawBufferPointer) -> Bool`, both bounds-checked against the event's own length byte.
- Produces (`WbMailboxLogic.swift`):
  - `protocol WbWordMemory { func load(_ address: UInt) -> UInt32; func store(_ value: UInt32, _ address: UInt) }`.
  - `struct WbQueue<M: WbWordMemory>` over a head-node address: `init(memory:head:)`, `func reset()`, `var isEmpty: Bool`, `func insertTail(_ node: UInt)`, `func removeHead() -> UInt?`, `func spliceAll(into other: WbQueue<M>)` (moves every node in order). Node layout and semantics per sheet §3. No interrupt masking inside; callers mask.
  - `protocol WbSystemPort { mutating func post(opcode: UInt16, payload: UnsafeRawBufferPointer); mutating func takeResponse() -> (opcode: UInt16, status: UInt8)?; func nowMs() -> UInt32 }`.
  - `struct WbSystemClient<P: WbSystemPort>`: `var isUnresponsive: Bool`, `mutating func send(opcode: UInt16, payload: UnsafeRawBufferPointer) -> UInt8` (posts, polls `takeResponse` until 2000 ms pass wrap-safely; returns its status, `0xFF` on timeout or on any call after the latch; after the latch it does not call `post`). The poll loop is a separate `@inline(never)` method so the gate can pin it.
  - `struct WbBootSequencer` with `enum State { reset, waitingForReady, bleInitPending, ready, bleFailed }`, `mutating func started()`, `mutating func readyEventSeen()`, `mutating func bleInitFinished(status: UInt8)`, `var state`, `var cpu2Ready: Bool` (true from `bleInitPending` on: CPU2 answers the flash-sharing protocol even if BLE_Init is rejected, matching today's `cpu2_state`).

- [ ] **Step 1: Write the failing tests**

```swift
// WbMailboxCodecTests.swift
@Test func bleInitEncodesGoldenBytes() {
    var buf = [UInt8](repeating: 0, count: WbBleInitParams.encodedLength)
    let n = buf.withUnsafeMutableBytes { WbBleInitParams.smkDefaults.encode(into: $0) }
    #expect(n == WbBleInitParams.encodedLength)
    #expect(buf == goldenBleInit)          // goldenBleInit = sheet §11, as a literal
}
@Test func bleInitRefusesShortBuffer()       // encode into encodedLength - 1 bytes returns 0
@Test func opcodesAndTypesMatchSheet()       // every constant equals its sheet §4/§7 value
@Test func layoutMatchesSheet()              // every WbLayout constant equals its sheet §2/§4 value
@Test func commandCompleteParses()           // a well-formed CC event for 0xFC66, status 0 -> (0xFC66, 0)
@Test func eventLengthBeyondBufferIsRejected() // length byte 200, buffer 12 bytes -> nil, and wbIsReadyEvent false
@Test func readyEventRecognised()            // sheet §7 ready event bytes -> true; another sub-event -> false

// WbMailboxLogicTests.swift (FakeMemory: [UInt: UInt32] dictionary conforming to WbWordMemory)
@Test func emptyQueueAfterReset()            // isEmpty, removeHead() == nil
@Test func queueKeepsOrderUnderInterleavedInsertAndRemove() // insert a,b; remove == a; insert c; remove b, c; empty
@Test func spliceMovesAllNodesInOrder()      // src a,b,c -> dst (already holding x) yields x,a,b,c; src empty
@Test func sendReturnsResponseStatus()       // fake answers (0xFC66, 0x00) on 3rd poll -> 0x00, not latched
@Test func timeoutLatchesAndBlocksLaterCommands() // fake never answers, clock advances 2001 ms -> 0xFF, isUnresponsive; next send returns 0xFF and post count stays 1
@Test func timeoutIsWrapSafe()               // start at 0xFFFF_FF00, never answers -> times out after 2000 ms, not at once
@Test func bootStaysWaitingWithoutReady()    // started(); no readyEventSeen -> state waitingForReady, cpu2Ready false
@Test func bootRejectedBleInitKeepsCpu2Ready() // started, ready, bleInitFinished(0x01) -> bleFailed, cpu2Ready true
```

- [ ] **Step 2: Run, expect FAIL** — `SMK_HOST_TESTS_ONLY=1 swift test --jobs 2 --filter WbMailbox` fails to compile (types missing).
- [ ] **Step 3: Implement** the two files to the Interfaces above. Top-of-file comment: sources cited, not derived from ST code.
- [ ] **Step 4: Run, expect PASS** — same command, all tests pass; then the full `SMK_HOST_TESTS_ONLY=1 swift test --jobs 2` passes.
- [ ] **Step 5: Commit** — `git add Sources/SMKCore/WbMailbox*.swift Tests/SMKCoreTests/WbMailbox*Tests.swift`, message `SMKCore: STM32WB mailbox codec, queue, system client, boot sequencer`.

### Task 4: Mailbox and system commands (port side)

**Files:**
- Create: `ports/stm32wb/WbMailbox.swift`
- Create: `ports/stm32wb/WbShci.swift`
- Modify: `ports/stm32wb/platform/cortex_m_intrinsics.c` (add `void smk_dmb(void)` only if Swift has no barrier)

**Interfaces:**
- Consumes: Task 3's codec and logic types; `rcc`, `pwr`, `exti` register blocks from `ClockInit.swift` (move `exti` there if it lives only in `HwIpcc.swift`, rewritten, not copied); `smk_irq_disable_save()` / `smk_irq_restore(_:)`, `smk_cpu_sev()`, `smk_cpu_wfe()` from `cortex_m_intrinsics.c`; `smk_now_ms()`.
- Produces (`WbMailbox.swift`):
  - A fresh swift-mmio `@RegisterBlock` for IPCC at the RM0434 base (sheet §5).
  - `struct WbVolatileMemory: WbWordMemory` (swift-mmio 32-bit register views at runtime addresses).
  - Section-placed shared storage: reference table first in `@section("MAPPING_TABLE")`, sub-tables in `"MB_MEM1"`, pools and buffers in `"MB_MEM2"` (sheet §1), sized from `WbLayout`, buffer sizes as today (`ble_hid_wb.c` lines 191-201, as numbers).
  - `enum WbMailbox`: `static func resetChannels()` (replaces `smk_ipcc_reset`, same timing: before tables), `static func initTables()`, `static func startCpu2()` (sheet §6 boot order), `static var bleCommandBuffer: UnsafeMutableRawBufferPointer`, `static func sendBleCommand()`, `static var aclBuffer: UnsafeMutableRawBufferPointer`, `static func sendAcl()`, `static var aclCanSend: Bool`, `static func takeBleEvent() -> UnsafeMutableRawPointer?` (from the local FIFO the RX interrupt fills), `static func releaseEvent(_ packet: UnsafeMutableRawPointer)` (local pending queue; flushes now, or arms the TX-free interrupt when CPU2 still holds the release channel), `static func takeSystemEvent() -> UnsafeMutableRawPointer?`, plus `WbSystemPort` conformance (`struct WbHardwareSystemPort`).
  - `@c func IPCC_C1_RX_IRQHandler()` and `@c func IPCC_C1_TX_IRQHandler()` (strong overrides of the startup file's weak vectors).
  - Traces: the traces table and its queue are initialised so CPU2 sees valid tables; trace events are released straight back (dropped), never delivered.
- Produces (`WbShci.swift`):
  - `enum WbShci`: `static func bleInit() -> UInt8`, `static func flashEraseActivity(on: Bool) -> UInt8`, `static func setFlashActivityControlSem7() -> UInt8`, `static var isUnresponsive: Bool`, all through one shared `WbSystemClient<WbHardwareSystemPort>`.
  - `func smk_wb_cpu2_unresponsive() -> Int32` (plain Swift, same meaning as today).

- [ ] **Step 1: Write `WbMailbox.swift`** to the Interfaces; DMB before every channel flag set and after every flag read that hands a buffer over; queue edits shared with the interrupt under `smk_irq_disable_save`.
- [ ] **Step 2: Write `WbShci.swift`.**
- [ ] **Step 3: Self-check** — `grep -nE '\.pointee|String' ports/stm32wb/WbMailbox.swift ports/stm32wb/WbShci.swift` prints nothing; every IPCC register and bit used is cited to RM0434.
- [ ] **Step 4: Commit** — `ports/stm32wb: Swift mailbox and system commands (not yet built)`. Not built yet: Task 6 switches the build over.

### Task 5: BLE transport (port side)

**Files:**
- Create: `ports/stm32wb/BleHidWb.swift`

**Interfaces:**
- Consumes: `WbMailbox`, `WbShci`, `WbBootSequencer`, `WbBleInitParams.smkDefaults`; `smk_enable_lse_and_rf_wakeup_clock()`; `smk_bond_storage_init()`; `smk_ble_hid_gatt_setup()`; BTstack's run loop and `hci_init`.
- Produces:
  - `@c(init_ble_hid) func initBleHidWb()` (the nRF pattern, `ports/nrf52840/BleHidSdc.swift`), same steps and order as today's `init_ble_hid()`.
  - `@c func smk_ble_poll()`; `@c func hal_time_ms() -> UInt32`; `@c func hal_cpu_disable_irqs()`, `hal_cpu_enable_irqs()`, `hal_cpu_enable_irqs_and_sleep()`.
  - `func smk_wb_cpu2_ready() -> Int32` (plain Swift, `WbBootSequencer.cpu2Ready`).
  - A Swift `hci_transport_t` mirror (layout pattern from `BleHidSdc.swift`; set `canSendPacketNow` to a real function, since this transport is asynchronous, as today) and a run-loop data source whose poll handler drains system events, advances the sequencer, sends BLE_Init once on Ready, then delivers HCI events and ACL data to BTstack and releases each buffer.
  - HCI event delivery bounds-checks each event's length (Task 3 codec) before handing it to BTstack.

- [ ] **Step 1: Write `BleHidWb.swift`** to the Interfaces.
- [ ] **Step 2: Self-check** — as Task 4 Step 3; every behaviour that differs from today's `ble_hid_wb.c` is listed in the commit message (target: none).
- [ ] **Step 3: Commit** — `ports/stm32wb: Swift BLE transport (not yet built)`.

### Task 6: Switch-over, build and gate

**Files:**
- Delete: `ports/stm32wb/HwIpcc.swift`, `ports/stm32wb/platform/ble_hid_wb.c`, every ST file and stand-in listed in the spec's "Deleted" paragraph.
- Modify: `ports/stm32wb/CMakeLists.txt` (swift_srcs: add the 3 port files and the 2 SMKCore files, drop `HwIpcc.swift`; drop `stm32wb_ipcc_srcs` except `cortex_m_intrinsics.c`; drop `ble_hid_wb.c`; delete the long vendoring comments), `ports/stm32wb/BridgingHeader.h` (drop ST includes and comments that name deleted files), `ports/stm32wb/FlashBackend.swift` (drop the `@_extern` `SHCI_*`, `smk_wb_cpu2_ready`, `smk_wb_cpu2_unresponsive` declarations; call `WbShci` and the Swift functions; update the comments naming `ble_hid_wb.c`), `ports/stm32wb/linker/*.ld` (delete `BLE_DRIVER_CONTEXT` and `SYSTEM_DRIVER_CONTEXT`; keep `MAPPING_TABLE`, `MB_MEM1`, `MB_MEM2`, `_siMB_MEM2`), `ports/stm32wb/platform/platform_glue.c` (comments only), `tools/build_all.sh`, `tools/poll_functions.txt`.

**Interfaces:**
- Gate (`tools/build_all.sh`, stm32wb only): FAIL if `nm` shows any of `TL_Init TL_Enable TL_MM_EvtDone shci_init shci_send LST_insert_tail HW_IPCC_Enable`; FAIL unless the reference-table symbol's address is `20030000`.
- Poll list: remove `stm32wb:shci_cmd_resp_wait`; add the `WbSystemClient` poll method (its exact mangled name from `nm`) and every other new wait loop.

- [ ] **Step 1:** Make the deletions and edits. `grep -rnE 'tl_mbox|shci_tl|stm_list|mbox_def|HW_IPCC_|ble_hid_wb\.c|HwIpcc' ports/ tools/` prints only intentional history mentions (none expected).
- [ ] **Step 2:** `SMK_HOST_TESTS_ONLY=1 swift test --jobs 2` passes.
- [ ] **Step 3: STOP and ask the orchestrator to run** `tools/build_all.sh --only stm32wb --check-polls` (heavy-job rules). Expected: `PASS build stm32wb`, the new ST-symbol and table-address checks pass, all stm32wb polls PASS, flash ≤ 95978.
- [ ] **Step 4:** Fix what the build reports, repeating Step 3 until clean.
- [ ] **Step 5: Commit** — `ports/stm32wb: switch to the Swift mailbox; delete ST files`.

### Task 7: Review, docs and size row

**Files:**
- Modify: `CLAUDE.md` (STM32WB sources table; replace the "Vendored files are byte-identical" and "`hci_tl.c` is excluded" paragraphs; licence paragraph: ST conflict removed by this rewrite, build-only, earlier commits still hold ST files, BTstack's no-commercial-use clause unresolved for stm32wb and nrf52840dk; the SMKCore table gains the two files as the fourth exception to the six-lists rule), `docs/superpowers/notes/follow-ups.md` (replace the ST item under "Deferred by decision" with the BTstack question; add the NUCLEO-WB55 hardware check from the spec), `docs/superpowers/notes/swift64-sizes.md` (row `wb-mailbox` from the full gate).

- [ ] **Step 1 (orchestrator):** Interface check from Task 2 re-run against the built ELF's section and symbol layout; independent review of Tasks 4-6 against AN5289 §14 (boot order, channel use, buffer ownership, reset-before-tables).
- [ ] **Step 2:** Docs edits above.
- [ ] **Step 3 (orchestrator):** full gate `tools/build_all.sh --label wb-mailbox --check-polls` under the heavy-job rules; move the appended row after `followups3`; expected 0 FAIL.
- [ ] **Step 4:** Commit docs and the size row; update memory `project_stm32wb_license_conflict.md`.
