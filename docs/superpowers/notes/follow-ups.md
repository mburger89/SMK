# Follow-ups

Open work after the flash-backed keymap store, bond persistence and F2 (branch `swift-6.4-adoption`,
gate baseline `6.4.2-bonds`, 2026-11-27). IDs F1-F4 and R7 match
`docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md` (sections 9 and 11). Tick items off
here as they land. Items 1-6 landed 2026-11-27 (F1 on smk_configurator branch `commit-erase-timeout`, the rest
on `swift-6.4-adoption`), all build-only.

## Code work (can be done without hardware)

1. [x] **F1: configurator COMMIT/ERASE timeout** (repo `~/esp/smk_configurator`,
   `USBRawHIDTransport.swift:93`). The response timeout is 1000 ms for every opcode; a COMMIT or ERASE
   on stm32f4 (16 KB sector erase) or nrf52840dk (85 partial-erase pulses in 2 ms timeslots, an
   estimated 0.4-0.8 s more while connected) may exceed it, and the configurator then reports a failure
   for a save that actually worked. Give COMMIT and ERASE at least 5 s, and check that the opcode
   echoed in `response[1]` matches the request. Small.
2. [x] **R7: feather_nrf52840 stops before USB starts.** `Sources/smk/Main.swift`'s `app_main_swift`
   returns on an empty matrix (`cfg.rowPins.isEmpty || cfg.colPins.isEmpty`) before
   `init_wired_link()`, and this board declares a 0x0 matrix on purpose. Let a zero-key board continue
   past the check (USB, keymap store) without scanning. Blocks every feather hardware check (H1, H2,
   H5) and the pending SCB->VTOR re-confirmation. Small, but a behaviour change: decide what a
   zero-key board should do.
3. [x] **Weak stack-protector guard on the hand-rolled ARM ports.** `__stack_chk_guard` is a `.bss`
   symbol (`nm` type `B`) on stm32f4, stm32wb, nrf52840dk and samd21, so the canary is zero or a fixed
   constant, never random. Seed it at boot, before the first Swift call, from a real entropy source
   where one exists (nRF52840 RNG, STM32WB RNG; STM32F411 and SAMD21 have no TRNG, so fall back to
   something per-device such as the unique ID mixed with an uninitialised-RAM read). Confirm first
   where the definition comes from (newlib-nano's ssp or elsewhere) and whether a constructor already
   sets it. Small to medium.
4. [x] **F3: move RP2040 onto `FlashKeymapStore`.** Write a `FlashBackend` over pico-sdk
   `flash_range_erase/program` (keeping the `~Copyable` IRQ-off critical section) and delete
   `ports/rp2040/KeymapStoreFlash.swift`'s own frame logic, so three store implementations remain
   instead of four. Brings the RP2040 family the shared store's power-loss guarantees (magic last,
   read-back verify). Medium; build-only verifiable plus the host tests.
5. [x] **F4: SysTick stall compensation (Cortex-M4 ports).** A flash stall longer than 1 ms loses
   `smkTickMs` time (see CLAUDE.md, "The SysTick ms clock loses time..."). Optional: use DWT CYCCNT
   to measure the stall and add the missed ticks back. Matters mostly for stm32f4 (a sector erase of
   hundreds of ms) and stm32wb (about 21 ms lost per erased page). Medium; worth it only if a timeout
   is seen to misbehave.
6. [x] **RP2350 last flash sector (pico2, pico2_w).** pico-sdk's default bond-bank offset keeps clear
   of the last sector on RP2350 (`btstack_flash_bank.h`: `PICO_FLASH_SIZE_BYTES - FLASH_SECTOR_SIZE -
   ...` on RP2350), apparently for the RP2350-E10 erratum workaround. SMK's keymap store *is* the last
   sector on every RP2040-family board. Read the erratum and decide whether pico2/pico2_w must move the
   keymap (and with it the bond banks) one sector lower. Investigation first; small.

7. [x] **Stack-protector guard on the RP2040 family.** `main()` now seeds `__stack_chk_guard` from 64
   ROSC RANDOMBIT samples (`ports/rp2040/StackGuardSeed.swift`; `pico_rand` cost 1.4-1.8 KB and failed the
   +2 % gate on pico/pico2). Before, newlib's `__stack_chk_init` constructor set the constant 0xFF0A0000.
   The gate `stackguard` check covers all five boards.

8. [ ] **stm32wb: BLE does not recover after an HCI hardware error.** BTstack's internal power cycle never
   re-runs the init sequence. Needs a `hardware_error_callback` doing `hci_power_control` OFF then ON, plus a
   transport-ready kick (the transport itself boots CPU2 only once).

### STM32WB mailbox, deferred by the final review

- No Ready timeout and no guard for CPU2 already running (bootloader or debugger core reset): `resetChannels`
  masks CPU2, `initTables` zeroes the pool under it, no Ready arrives, BLE stays off until a power cycle, and
  flash takes semaphore 2 + PESD only.
- No traces pool (facts sheet O7).
- A FUS Ready is treated as the stack's Ready: BLE_Init then goes to FUS, and a timeout latches and disables
  the keymap store until reset.
- Gate idea: fail if `swift_once` ever uses a `wb*_Wz` token.
- The `WbSystemClient` entry in `tools/poll_functions.txt` is a generic-specialisation mangled name and breaks
  on a signature change.
- The NVIC ISER comment in `WbMailbox.swift` cites RM0434; it should cite the ARMv7-M ARM or PM0214.

## Known gaps, documented, no fix planned yet

- stm32wb: a second bond-bank migration within one boot used to erase at runtime (CPU2 may refuse it while
  connected); FIXED, build-only: `smk_bond_maintain` blanks the spare from the main loop while disconnected.
  Residual: a second migration inside the same connection still erases at runtime.
- stm32wb: a keymap COMMIT/ERASE while a BLE connection is up will probably time out (CPU2 needs
  >= 25 ms of RF idle). Workaround documented: disconnect BLE before uploading.
- stm32wb: SHCI command waits are bounded to 2 s (`WbSystemClient`) with a CPU2-unresponsive latch; FIXED, build-only. Residual: a timeout inside a flash run's `end()` (EraseActivity
  OFF) leaves CPU2's erase-activity state unknown, the next run is refused until reboot; and a CPU2 answering
  after 2 s is never reconciled (the latch is permanent until reset). A BLE_Init failure leaves BTstack parked
  in INITIALIZING (no retry, no error surfaced to the user).
- nrf52840dk: a bond bank torn mid-erase (power loss) could read 0xFF while under-erased; FIXED, build-only:
  every bank erase is journaled (page `0xFC000`) and an unfinished one is redone at boot. Residual: a power
  loss during the journal-page erase, about once per 512 bank erases.

- SysTick clock (F4): `smk_now_ms/us` are monotonic only for main-context readers. A reader in an ISR of
  higher priority than SysTick could see the new `smkLastCyc` with the old `ms` and step back. No ISR
  calls them today; keep it that way or make the ISR publish both atomically.
- `--check-polls`: a plain backward `b` now counts only when walking forward from its target hits a
  conditional branch first, and multi-loop functions carry `#N` (see CLAUDE.md). What remains: the
  counter is a linear-sweep heuristic over objdump text (an `it` block's conditional `b` or a loop
  entered through a computed jump is not modelled), and `#N` pins "N loops exist", not "this exact loop
  is the poll", so a refactor that legitimately adds or removes an unrelated loop in such a function
  needs its `#N` updated by hand.
- RP2040-family stack guard: pico2 and pico2_w now mix 6 raw RP2350 TRNG words into the canary (ROSC samples
  stay in as the fallback if the TRNG wait times out). Only the RP2040 boards (pico, pico_w, smk_kbd_rp2040)
  still rely on ROSC RANDOMBIT, a weak source (correlated samples, as pico-sdk's own `pico_rand` notes), so
  there the canary is hard to guess, not cryptographically random. Hardware-unverified on RP2350.
- stm32wb stack guard: now checks `PWR_CR4.C2BOOT` and skips the RNG word if CPU2 was already released; FIXED, build-only.

## Hardware checks still pending

Full procedures: CLAUDE.md and the storage design spec.

- **Black Pill (stm32f4):** storage H1, H2, H7.
- **NUCLEO-WB55RG (stm32wb):** storage H1, H2, H4, H6 (ECC x8 address scale, FSD semantics).
- **NUCLEO-WB55RG mailbox** (HCI Layer extended firmware on CPU2): BLE comes up, pairs, types, reconnects
  after reset; keymap COMMIT while disconnected; flash runs still take SEM7; CPU2 clears CH1F after reading
  each BLE command (else BLE stalls after the first command); command-complete/status events left in the command
  or command-status buffer (never released) do not stall CPU2 over a long session; note which offset the system response uses (0 or 8); USB
  keeps enumerating after BLE_Init (Sem5); with controller-to-host flow control off (no HNOCP),
  long ATT traffic does not overrun CPU2 or stall the link, and never trips the RX drain's 16-node cap
  (a false queue fault); CC/CS in a pool buffer is released; check CPU2 accepts it.
- **nrf52840dk:** storage H1-H4 (1 ms partial erase and 2 ms slot spacing on silicon; COMMIT response
  time under 1 s; bonds survive reset; ~60 pair/remove cycles for a bank migration). Replace the
  placeholder pin map in `boards/nrf52840dk.json` first.
- **feather_nrf52840:** H1, H2, H5 after R7; SCB->VTOR fix re-confirmation.
- **Pico W / Pico 2 W:** BLE comes up at all (first time the transport is linked); pair, reset,
  reconnect without re-pairing; keymap upload and bonds survive each other in both orders.
- **smk_kbd_rp2040:** the same bond check once the board is back from fab and PatchRAM is confirmed.
- **samd21:** blocked on USB enumeration (needs a USB-TTL adapter on D6 for the debug UART).
- **ARM debounce:** first real ARM matrix: look for ghost or double presses with the eager policy.
- **esp32c6:** `tools/sdkconfig.size` overlay and the battery/idle overlays (battery design H1-H10)
  before anything moves into `sdkconfig.defaults`.

## Deferred by decision

- BTstack licence (stm32wb, nrf52840dk): `~/btstack/LICENSE` clause 4 (no commercial use) is a restriction
  GPL-3.0 does not allow. Do not distribute builds of these ports until resolved. pico-sdk's bundled BTstack
  has its own terms (unchecked). The ST SLA0044 conflict was removed by the Swift mailbox rewrite; earlier
  commits in git history still contain the ST files.
