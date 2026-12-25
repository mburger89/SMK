# RP2040 + RM2 boards: smk_kbd_rp2040 Rev B and Ortho60 RP2040

Date: 2026-12-24. Status: design, approved approach (user picked "switch to the RM2 module").

## Why

The user plans to sell keyboards running this firmware, on either an ESP32-C6 or an RP2040.
For a sold product the third-party licences inside each firmware image are what matter
(the user owns SMK's own GPL code). On the RP2040 the blocker is BTstack (BlueKitchen
licence clause 4: no commercial use). Raspberry Pi's grant (`~/pico-sdk/src/rp2_common/pico_btstack/LICENSE.RP`)
lifts that for products that "use or are derived from" Pico W, Pico 2 W or the RM2 module.
The CYW43 driver's Raspberry Pi licence (`~/pico-sdk/lib/cyw43-driver/LICENSE.RP`) allows use
with any RP2040. So an RP2040 keyboard whose radio is an RM2, driven through pico-sdk's own
`pico_cyw43_arch` + `pico_btstack_cyw43`, is sellable. The RM2 is also FCC/CE modular-certified,
which avoids a chip-down radio's certification cost.

Both RP2040 keyboard PCBs already use an RM2 on the Pico W's default pins; the firmware does not:

- **smk_kbd_rp2040 Rev B** (`~/esp/SMK_Keyboard/smk_kbd_rp2040/`, README "Why RM2 (Rev B change)").
  The firmware's `smk_kbd_rp2040` target still drives Rev A's chip-down CYW43439 over a UART
  (GPIO18-23/28) with a Murata PatchRAM blob. Rev A is abandoned (it needed HDI fab).
- **Ortho60 RP2040** (`~/esp/SMK_Ortho60/`, README "RP2040 board (ortho60_rp2040)", design
  `docs/superpowers/specs/2026-11-27-ortho60-rp2040-design.md` there). The ortholinear board the
  user is working on. No firmware board exists for it yet.

This is not legal advice; the user should have the licensing checked before selling.

## Goals

1. `smk_kbd_rp2040` builds for Rev B: RM2 over gSPI through `pico_cyw43_arch` +
   `pico_btstack_cyw43`, exactly as `pico_w` does, keeping its own matrix, RGB and VBAT pins.
2. A new board `ortho60_rp2040` builds the same way, with its own board file, default keymap,
   60-LED RGB chain and LED power enable.
3. The Rev A radio path is gone from the tree: no BTstack-over-UART, no Murata blob.
4. Both boards pick USB or Bluetooth automatically.
5. Both boards are gate targets (`tools/build_all.sh`), with a new size baseline.
6. A section 7 linking exception, plus a short "Selling builds" note that records, per target, which licences apply and whether builds
   may be sold.

## Non-goals

- Anything on ESP32-C6 (its stack is ESP-IDF + NimBLE + Espressif's controller, all Apache-2.0;
  nothing to change). A firmware board for the **Ortho60 C6** variant is also out of scope (it has a
  CH9350L and RGB; separate piece of work if wanted).
- Replacing BTstack anywhere, or touching stm32wb / nrf52840dk (they stay "do not sell").
- Battery monitoring on RP2040 (no RP2040 battery code exists today; the Ortho60 README notes it is
  missing). VBAT sense pins are recorded, not used.
- Wi-Fi.
- Remembering the connection mode across power cycles.
- Hardware bring-up: neither board has been built. Everything here is build-only.

## Anti-goals

- Hand-rolling the CYW43 gSPI or HCI transport, or copying pico-sdk BTstack glue into the repo.
  The licence argument rests on using Raspberry Pi's own integration unchanged.
- Changing the pico_w / pico2_w builds' behaviour or size.

## Facts the builder needs

| | smk_kbd_rp2040 Rev B | ortho60_rp2040 |
|---|---|---|
| Rows (sense, COL2ROW) | GPIO0-4 | GPIO0-4 |
| Cols (strobe) | GPIO5-16 | GPIO5-16 |
| Matrix | 5x12, row 4 = 5 keys, 2U at col 5, none at col 6, 5 keys (59 keys) | 5x12, all 60 positions |
| RGB data | GPIO17, 59 SK6812MINI-E | GPIO17 (via SN74LV1T125), 60 SK6812MINI-E, serpentine (row 0 left to right, row 1 right to left, ...) |
| LED power | always on | gated: GPIO18 high = on (100 k pull-down, off at reset and BOOTSEL) |
| Radio | RM2, WL_ON 23, DATA 24, CS 25, CLK 29 (pico-sdk `CYW43_DEFAULT_PIN_*`) | same |
| VBAT sense | GPIO26 / ADC0 (unused) | GPIO26 / ADC0 (unused) |
| Flash | W25Q16JV, 2 MB | GD25Q16E, 2 MB; boot2 / quad-enable not verified |
| Radio bus note | short lines | long gSPI lines (about 72-80 mm); README asks for a build option `CYW43_PIO_CLOCK_DIV_INT=4` if the default clock fails |
| Source of truth for pins | Rev B schematic `~/esp/SMK_Keyboard/smk_kbd_rp2040/smk_kbd_rp2040.kicad_sch` (+ README table) | `~/esp/SMK_Ortho60/README.md` pin map / `generate_rp2040.py` netlist |

The current firmware board file for smk_kbd_rp2040 is `boards/kbd_rp2040.json` (its `comment`
still describes the Rev A UART pins).

## Approaches considered

1. **Use the RM2 through pico-sdk's Pico W integration (chosen).** Hardware already done; firmware
   reuses the pico_w path. Sellable under Raspberry Pi's grants, certified radio. Cost: about
   +260 KB flash per board for the CYW43 firmware blob (pico_w saw +258 KB).
2. Keep a chip-down radio and replace BTstack with NimBLE (Apache-2.0). Rejected: the PCBs
   already moved to the RM2, and a chip-down radio still needs its own certification.
3. Write a Swift BLE host. Rejected: largest work, interop risk, needs its own Bluetooth SIG
   qualification testing.

## Decisions

- **One RM2 path for both boards.** In `ports/rp2040/CMakeLists.txt` the BLE branch currently keyed
  on `PICO_BOARD` being `pico_w`/`pico2_w` covers smk_kbd_rp2040 and ortho60_rp2040 too. pico-sdk
  needs `PICO_CYW43_SUPPORTED=1` (and whatever else `pico_w`'s board header sets for CYW43) while
  `PICO_BOARD` stays a non-W descriptor, or a small custom board header; the builder picks
  whichever pico-sdk supports cleanly, preferring no custom board header if the defines suffice.
- **BLE bring-up is `BleHidPicoW.swift`'s** (`cyw43_arch_init()` then the shared
  `smk_ble_hid_gatt_setup()`), compiled for all four RM2/CYW43 boards. Bonds come from
  `btstack_cyw43_init()` as on pico_w (flash-bank TLV at size - 12 KB / - 8 KB on a 2 MB part,
  keymap at size - 4 KB, as pico_w today).
- **Delete:** `ports/rp2040/BleHidKbdUart.swift`, `ports/rp2040/platform/uart_driver_vtable.c`,
  `ports/rp2040/platform/cyw43439_patchram.c`, `smk_rp2040_bond_tlv_setup()` and the
  `SMK_BOND_NO_SPARE_ERASE` path in `ports/rp2040/platform/smk_bond_tlv.c` / CMake if nothing else
  uses them, the `btstack_chipset_bcm.c` / `hci_transport_h4.c` / `pico_btstack_run_loop_async_context`
  linking for that board. Keep the `_Static_assert` layout checks.
- **Board identity.** smk_kbd_rp2040 keeps its name, `SMK_BOARD_KBD_RP2040` define and
  `boards/kbd_rp2040.json` (comment rewritten for Rev B). The new board is
  `SMK_TARGET_BOARD=ortho60_rp2040`, `./build_rp2040.sh ortho60_rp2040`, define
  `SMK_BOARD_ORTHO60_RP2040`, board file `boards/ortho60_rp2040.json`, added to `BOARDS` in
  `generate_default_keymap.sh` (before the `"define": null` entry). Both get `SMK_RGB_AVAILABLE`
  and the PIO RGB driver.
- **Ortho60 default keymap:** a plain 5x12 ortholinear layout, written in the board file's own
  `layers` (not `layersFrom`): layer 0 = number row + QWERTY with Esc/Tab/Ctrl/Shift/Enter/Backspace
  on the edges and a bottom row with modifiers, a space key, `mo:1`, arrows; layer 1 = F-keys,
  `toggle_conn`, and `trans` elsewhere. The user can change it later with the configurator; the
  exact key placement is the builder's, kept close to common 5x12 ortho boards.
- **VLED enable (ortho60 only):** drive GPIO18 high before the RGB chain is first written, and only
  when RGB is in use. Done in Swift where the board's RGB is set up.
- **RGB brightness (orchestrator's call):** there is no cap today (`Main.swift` lights a pressed key
  255,255,255), and the Rev B README says firmware must cap brightness. Cap every channel at 25 %
  (scale to at most 64 of 255) inside the RP2040 PIO LED driver (`LedStripDriverPIO.swift`), as one
  named constant, so ESP32-C6 output is unchanged. 25 % is a starting value, not a measured power
  budget (hardware check below).
- **Radio clock:** expose a CMake option `SMK_CYW43_SLOW_CLOCK` (default OFF) that sets
  `CYW43_PIO_CLOCK_DIV_INT=4`, so the ortho60 bring-up can switch to the slower clock without
  editing files.
- **Ortho60 clock settings:** its README asks for `PICO_XOSC_STARTUP_DELAY_MULTIPLIER=64`; set it for
  ortho60_rp2040 only. Its README also warns the flash clock may need capping (long QSPI tracks):
  add a CMake option `SMK_FLASH_SLOW_CLOCK` (default OFF) that raises `PICO_FLASH_SPI_CLKDIV`
  (e.g. to 4) for bring-up, mirroring `SMK_CYW43_SLOW_CLOCK`.
- **GD25Q16E boot2:** keep pico-sdk's default boot2 for `PICO_BOARD=pico` unless the GD25Q16E
  datasheet (check `~/esp/SMK_Ortho60` or `~/esp/smk_shared` datasheets, else the public
  datasheet) shows its status-register write is incompatible with it; if unsure, record it as a
  hardware check rather than switching to the slow generic boot2.
- **Gate:** add `ortho60_rp2040` as a 12th target; update the rp2040-family checks (bond symbols,
  keymap store offset `001ff000`, stack guard, poll entries mirrored from pico_w where they apply).
  Record a new baseline row (both boards grow on purpose). Every other target must be byte-identical
  to a fresh gate build of main before this branch (main's latest row is `followups3`; the
  `wb-mailbox` row lives on the unmerged stm32wb branch). Note pico2 and nrf52840dk already sit
  about 1.8 % over `6.4.2-bonds`, so measure against main, not only against the gate's default row.
- **Selling note:** a "Selling builds" section in README.md (and a pointer in CLAUDE.md's Supported
  Targets), listing per target the licences that matter and a plain verdict: esp32c6, smk_kbd_rp2040,
  ortho60_rp2040, pico_w, pico2_w sellable (RM2 or Raspberry Pi board required for the BTstack
  ones); pico, pico2, stm32f4, samd21, feather_nrf52840 no Bluetooth stack (pico-sdk BSD-3, TinyUSB
  MIT, vendor headers); stm32wb, nrf52840dk not sellable while BTstack is used. With "not legal advice".
- **Connection mode (user's choice: automatic), both RM2 boards only.** Send over USB while a
  host has the keyboard enumerated and not suspended (TinyUSB mounted), over Bluetooth otherwise;
  a charger that never enumerates counts as "no host". `toggle_conn` pins the other transport
  until the next power-off (orchestrator's call: simplest rule a user can predict). On every
  switch of the effective transport, send an all-keys-up report on the old one first, so no key
  sticks. The decision is a pure SMKCore function (host-tested: mounted/unmounted/suspended,
  override, release-on-switch); a per-board platform hook enables it, so every other target keeps
  today's behaviour (pico_w and pico2_w included). Other targets' sizes stay within the gate.
- **Licence (user's choice: add a linking exception).** Keep `LICENSE` (GPL-3.0 text) unmodified and
  add an "Additional permission under GNU GPL version 3 section 7" in a separate file
  (`LICENSE-EXCEPTION.md`), referenced from README and every place that states SMK's licence. It
  permits conveying SMK combined with chip-vendor libraries and radio firmware needed to run on that
  vendor's hardware, naming the ones in use today (BTstack as licensed by Raspberry Pi for its
  products, the CYW43 driver and its firmware, Espressif's ESP-IDF binary libraries, Nordic's
  SoftDevice Controller and MPSL, ST's CPU2 firmware), without those parts becoming GPL. It does not
  grant anything for BTstack under BlueKitchen's own terms. **Precondition, open:** the repo's
  initial commit (b0cf543, 2026-04-27, 673 lines) is authored "Anson Burger"; the user must confirm
  that code is theirs, or that Anson agrees, before this is merged. Wording to be checked by
  someone qualified before selling.
- **Docs:** CLAUDE.md's Supported Targets row and RP2040 sections for smk_kbd_rp2040 (no more
  UART/PatchRAM), a new row for ortho60_rp2040, and the memory note about the PatchRAM.

## Left to the builder

- Exact CMake structure of the shared RM2 branch, as long as pico_w/pico2_w output is unchanged.
- Ortho60 keymap details within the decision above.
- How the gate's per-target tables gain the new board.

## Hardware checks (when boards exist)

- Both boards: BLE advertises, pairs, types, reconnects after reset without re-pairing; USB HID
  enumerates; keymap upload survives reset and bonds survive an upload.
- Ortho60: radio comes up at the default gSPI clock, else rebuild with `SMK_CYW43_SLOW_CLOCK=ON`;
  LEDs stay dark until firmware enables GPIO18; boots from the GD25Q16E with the chosen boot2.
- Matrix scan and RGB order on real switches.
- Automatic mode: unplugged it types over Bluetooth; plugged into a computer it types over USB;
  plugged into a phone charger it stays on Bluetooth; switching never leaves a key stuck.
- LED current at the 25 % cap with all keys lit, on battery; raise or lower the cap from that.
- Ortho60: boots with the default flash clock, else rebuild with `SMK_FLASH_SLOW_CLOCK=ON`.
