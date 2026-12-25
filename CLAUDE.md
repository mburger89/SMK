# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

SMK (Swift Matrix Keyboard) is keyboard firmware written in **Embedded Swift** targeting the **ESP32-C6** (RISC-V). It uses ESP-IDF as its build system with a custom CMake step that invokes `swiftc` directly — `Package.swift` exists only for IDE/LSP support and is **not** the actual build system.

## Supported Targets

| Target | MCU | Build system | HID transport |
|---|---|---|---|
| ESP32-C6 | RISC-V | ESP-IDF / idf.py | BLE (NimBLE) + Wired (CH9350 UART); BLE HID boot + advertising hardware-verified on a real smk_kbd board after fixing 3 real bugs found via that testing — see `Sources/smk/BleHelper.swift` (BLE is fully Swift now) and `Sources/components/kb_main.c` |
| Pico | RP2040 ARM | CMake / Ninja + pico-sdk | USB HID (TinyUSB); boot + USB HID enumeration hardware-verified on a third-party RP2040 board (2026-08-16, on the post-`ports/common` refactor build) — enumerated as "SMK Keyboard" with both HID interfaces (boot keyboard + vendor keymap-upload channel) registered; matrix scan not yet verified against real switches (no matrix wired on that board) |
| Pico W | RP2040 ARM | CMake / Ninja + pico-sdk | USB HID + BLE (BTstack, scaffolded) |
| Pico 2 | RP2350 ARM (Cortex-M33) | CMake / Ninja + pico-sdk (`SMK_TARGET_BOARD=pico2`) | USB HID (TinyUSB); boot + USB HID enumeration hardware-verified on a Seeed XIAO RP2350 (same RP2350 chip, built with `PICO_BOARD=pico2`) — re-verified 2026-08-16 on the post-`ports/common` refactor build, enumerated as "SMK Keyboard" with both HID interfaces registered; matrix scan not yet verified against real switches (no matrix wired on that board) |
| Pico 2 W | RP2350 ARM (Cortex-M33) | CMake / Ninja + pico-sdk (`SMK_TARGET_BOARD=pico2_w`) | USB HID + BLE (BTstack, scaffolded); build-only, not yet hardware-verified |
| smk_kbd_rp2040 | RP2040 ARM (chip-down + RM2 radio module, CYW43439; Rev B) | CMake / Ninja + pico-sdk (`SMK_TARGET_BOARD=smk_kbd_rp2040`, `PICO_BOARD=pico_w`) | USB HID + per-key RGB (25 % brightness cap) + BLE (BTstack, the Pico W path: the RM2 is on the Pico W's pins); automatic USB/Bluetooth selection (USB when mounted and not suspended, `toggle_conn` pins the choice until power-off); build-only, not yet hardware-verified. Known gap: USB remote wakeup is advertised in `usb_descriptors.c` but never sent, and a suspended host makes the board use Bluetooth, so a keypress won't wake a sleeping computer over USB |
| ortho60_rp2040 | RP2040 ARM (chip-down + RM2 radio module) | CMake / Ninja + pico-sdk (`SMK_TARGET_BOARD=ortho60_rp2040`, `PICO_BOARD=pico_w`) | 5x12 COL2ROW (rows GPIO 0-4, columns 5-16), 60 SK6812 LEDs on GPIO17 with the LED rail (VLED) switched by GPIO18 (on only while an LED is lit), 25 % cap; USB HID + BLE with the same automatic selection as smk_kbd_rp2040; build-only, not yet hardware-verified. Same USB remote-wakeup gap: a keypress won't wake a sleeping computer over USB |
| nRF52840 | Arm Cortex-M4F | CMake / Ninja (no pico-sdk equivalent — vendored nRF5 SDK + sdk-nrfxlib + TinyUSB + BTstack) | USB HID + BLE HID (SoftDevice Controller over BTstack); build-only, not yet hardware-verified. Shares every source file and the `.bss`-zeroing fix with the `feather_nrf52840` board below, whose USB HID path *is* hardware-verified — so this board's remaining risk is its placeholder GPIO map and the BLE half, not the C-runtime/USB bring-up |
| nRF52840 Feather (`SMK_TARGET_BOARD=feather_nrf52840`) | Arm Cortex-M4F, same chip as nrf52840dk | CMake / Ninja, same source tree as nRF52840 above (`./build_nrf52840.sh feather`) | USB HID only for this board (BLE init call skipped — see `Sources/smk/Main.swift`'s `SMK_BOARD_FEATHER_NRF52840` branch); **USB HID enumeration hardware-verified 2026-09-02** — enumerated as "SMK Keyboard" (VID 0x16C0 / PID 0x05DF) with both HID interfaces registered (boot keyboard on usage page 0x01, vendor keymap-upload channel on 0xFF00); matrix scan is not verified and cannot be on this board (no matrix wired, 0x0 matrix declared on purpose). **The board name is wrong and kept only for continuity**: the physical board is a **Seeed XIAO nRF52840 Sense** (`INFO_UF2.TXT`: Board-ID `Seeed_XIAO_nRF52840_Sense`, UF2 bootloader 0.6.1, S140 v7.3.0), not an Adafruit Feather and not the nice!nano an earlier session guessed. Bringing this up took four real bugs, all found on hardware — see the "nRF52840 Feather board" section below |
| STM32F4 (WeAct Black Pill) | Arm Cortex-M4F | CMake / Ninja (hand-rolled — vendored cmsis-device-f4 + CMSIS_6 + TinyUSB, hand-written linker script) | USB HID (TinyUSB's `dwc2` driver); build-only, not yet hardware-verified. Runtime keymap store is real (sector 1, `ports/stm32f4/FlashBackend.swift`; see "Flash-backed keymap store" below): hardware checks H1, H2, H7 of the storage design still pending |
| STM32WB (NUCLEO-WB55RG) | Arm Cortex-M4 (+ on-chip Cortex-M0+ radio coprocessor running ST's own firmware) | CMake / Ninja (hand-rolled — vendored cmsis-device-wb + CMSIS_6 + TinyUSB + BTstack + STM32CubeWB's IPCC transport layer) | USB HID (TinyUSB's `fsdev` driver) + BLE HID (ST's HCI-Layer wireless coprocessor over BTstack); runtime keymap store (page 111) and persistent LE bonds (pages 109/110) over the CPU1/CPU2 flash-sharing protocol; build-only, not yet hardware-verified |
| SAMD21 (Seeed XIAO M0) | Arm Cortex-M0+ (armv6m, no LDREX/STREX — `ports/samd21/platform/armv6m_atomics.c` supplies `__atomic_*` via PRIMASK critical sections) | CMake / Ninja (hand-rolled — vendored TinyUSB `hw/mcu/microchip/samd21` DFP + linker script) | USB HID (TinyUSB's `dcd_samd` driver); runtime keymap store is real but unexercisable until USB works (last 4 KB of flash, `ports/samd21/FlashBackend.swift`, see "Flash-backed keymap store" below); **IN PROGRESS, not working yet** — DFLL48M clock bring-up and `tusb_rhport_init` both confirmed correct on real hardware (worked around a bootloader-locked GCLK2 USB clock channel — see `ports/samd21/ClockInit.swift`), but the device still never completes USB enumeration with a host. A UART debug channel (`ports/samd21/UartDebug.swift`, PA06/SERCOM0, 115200 8N1 TX-only) was added after LED-blink bit-decoding of the USB INTFLAG/EPINTFLAG registers proved unreliable; reading it needs a USB-to-TTL serial adapter (RX → XIAO D6, GND → GND), not yet available during this bring-up session |

Which targets' builds may be sold: see README's "Selling builds".

## Prerequisites

### All targets
- **swift-mmio submodule** (pinned at 0.1.1, `third_party/swift-mmio`): `git submodule update --init third_party/swift-mmio`. Its `@Register` macros run from a host plugin (`MMIOMacros-tool`) that `cmake/SwiftMMIO.cmake` builds on the first configure into the gitignored `.build_mmio_plugin/<swift version>/` cache — expect a one-time ~10-13 minute pause (it builds swift-syntax); every build dir after that reuses it. The plugin build clears `CC`/`CXX`/`ASM` first, because inside an ESP-IDF configure they point at `riscv32-esp-elf-gcc`, and SwiftPM would build swift-syntax's host C code with it. That used to break any fresh machine whose first build was esp32c6.

### Pinned SDK versions (the size gate's baseline depends on these)
`tools/build_all.sh` checks every target against the `6.4.2-rm2` row of `docs/superpowers/notes/swift64-sizes.md` (recorded after the RM2 radio boards landed, the first row with an `ortho60_rp2040` cell; `6.4.2-bonds` is the previous default, kept as a reference row, recorded after RP2040 bond persistence landed, which put pico_w/pico2_w's BLE transport in the link for the first time, about +258 KB each; `6.4.2-storage` is the pre-bonds reference row, recorded after the flash-backed keymap stores; `6.4.2-perf` is the pre-storage reference row, recorded after the flash/RAM cuts; `6.4.2-latency`, `6.4.2-phase4` and the earlier `6.4.2-sdk-2026-11-16` rows are pre-cut references and are much larger), all recorded on exactly these checkouts with Swift 6.4.2. Newer SDKs change firmware size on their own: TinyUSB's HEAD as of 2026-11-15 alone added 1,152 bytes to stm32f4 compared with its 2026-10-29 commit. A different checkout makes the +2 % check measure upstream drift instead of this repo's code. To move to newer SDKs, update this table and record a new baseline (`tools/build_all.sh --baseline <label>`, then point `AGAINST` in the script, or `--against <label>`, at it). The October `6.4-baseline` row was measured on SDK versions nobody recorded and is kept only as history.

| SDK | Path | Version / commit |
|---|---|---|
| ESP-IDF | `~/.espressif/v6.0.1/esp-idf` | `v6.0.1` (8c19b156); toolchain `riscv32-esp-elf` esp-15.2.0_20251204 |
| pico-sdk | `~/pico-sdk` | `2.2.0` (a1438dff), submodules initialized |
| TinyUSB | `~/tinyusb` | `052ae5ad8039263d274ad9ae3b140fbac6a08262`, plus `tools/get_deps.py samd2x_l2x` |
| CMSIS_6 | `~/CMSIS_6` | `69b5aa343e618b74ffb40ca2b13f73a0cda7ab76` |
| cmsis-device-f4 | `~/cmsis-device-f4` | `9192c7b9df75a142f2027ab266601fe061fc00b3` |
| cmsis-device-wb | `~/cmsis-device-wb` | `v1.12.4` (05abd6a7) |
| BTstack | `~/btstack` | `9edb5d82ea6ec4466a393415d65030929330acdf` |
| STM32CubeWB | `~/STM32CubeWB` | `v1.24.0` (7c5aa7dc) |
| sdk-nrfxlib | `~/sdk-nrfxlib` | `d5d9df6636e6cd3b149562c7234211c6cc505dcc` |
| nRF5 SDK | `~/nRF5_SDK` | 17.1.0 (`nrf5_sdk_17.1.0_ddde560.zip`) |
| ARM GCC | `/opt/homebrew/opt/arm-gcc-bin@14` | 14.3.Rel1 |
| Swift | `~/Library/Developer/Toolchains/swift-6.4.2-RELEASE.xctoolchain` | 6.4.2-RELEASE |

To pin a git checkout: `git -C <path> fetch --depth 1 origin <commit> && git -C <path> checkout <commit>`.

### ESP32-C6
- **ESP-IDF v6.0.1** installed via the standard installer (`~/.espressif/v6.0.1/esp-idf`) and sourced via `. ~/.espressif/v6.0.1/esp-idf/export.sh` — the real export script; a top-level `~/export-esp-idf.sh` (as a personal alias/symlink to the above) also works if you've set one up, but isn't created by ESP-IDF's installer itself
- **Swift 6.4.0-RELEASE or later** (all targets; RP2350's `armv8m.main` stdlib ships in the release toolchain from 6.4). Toolchain selection is `cmake/FindEmbeddedSwiftc.cmake`: newest release toolchain wins; override with `-DSWIFTC_PATH=`; snapshots need `-DSMK_ALLOW_SNAPSHOT=ON`. **After upgrading, delete your existing `build*/` dirs** — they cache the old `SWIFTC_PATH`.

### RP2040 / Pico
- **pico-sdk** at `~/pico-sdk` with submodules initialized (`git -C ~/pico-sdk submodule update --init`)
- **ARM toolchain with newlib**: `brew tap osx-cross/arm && brew install osx-cross/arm/arm-gcc-bin@14`
- **cmake ≥ 3.29, ninja, picotool**: `brew install cmake ninja picotool`
- **Swift 6.4.0-RELEASE or later** (all targets; RP2350's `armv8m.main` stdlib ships in the release toolchain from 6.4). Toolchain selection is `cmake/FindEmbeddedSwiftc.cmake`: newest release toolchain wins; override with `-DSWIFTC_PATH=`; snapshots need `-DSMK_ALLOW_SNAPSHOT=ON`. **After upgrading, delete your existing `build*/` dirs** — they cache the old `SWIFTC_PATH`.

### nRF52840
- **nRF5 SDK** (CMSIS device header + Cortex-M4 startup/linker script — modern `nrfx` no longer bundles these) at `~/nRF5_SDK` — download from Nordic's nRF5 SDK page (v17.1.0 or later) and unzip. Only `modules/nrfx/mdk/` is used.
- **sdk-nrfxlib** (prebuilt SoftDevice Controller + MPSL libraries) at `~/sdk-nrfxlib`: `git clone https://github.com/nrfconnect/sdk-nrfxlib ~/sdk-nrfxlib`
- **TinyUSB** at `~/tinyusb`: `git clone https://github.com/hathach/tinyusb ~/tinyusb`
- **BTstack** at `~/btstack`: `git clone https://github.com/bluekitchen/btstack ~/btstack`
- **ARM toolchain with newlib**: same `arm-gcc-bin@14` already required for RP2040 — no new install.
- **Swift Embedded ARM toolchain**: same one already required for RP2040/ESP32-C6 — `armv7em-none-none-eabi` has a real stdlib on every currently-installed toolchain (verified during this port's feasibility spike), no dev-snapshot requirement.
- **Feather nRF52840 Express variant**: no extra prerequisites beyond the above — `ports/nrf52840/tools/uf2conv.py`/`uf2families.json` (vendored byte-identical from microsoft/uf2, MIT-licensed) are checked into the repo, not a separate install.

### STM32F4
- **cmsis-device-f4** (CMSIS device headers + Cortex-M4 startup assembly for the STM32F4 series — no GCC linker script is shipped here, this project hand-writes its own) at `~/cmsis-device-f4`: `git clone https://github.com/STMicroelectronics/cmsis-device-f4 ~/cmsis-device-f4`
- **CMSIS_6** (ARM's own Cortex-M4 core headers — `cmsis-device-f4` depends on this separately, per that repo's own README) at `~/CMSIS_6`: `git clone https://github.com/ARM-software/CMSIS_6 ~/CMSIS_6`
- **TinyUSB** at `~/tinyusb` (same checkout already required for RP2040/nRF52840 — no new clone needed if you have one).
- **ARM toolchain with newlib**: same `arm-gcc-bin@14` already required for RP2040/nRF52840 — no new install.
- **Swift Embedded ARM toolchain**: same one already required for RP2040/nRF52840/ESP32-C6 — `armv7em-none-none-eabi` has a real stdlib on every currently-installed toolchain (re-verified during this port's planning), no dev-snapshot requirement.

### STM32WB
- **cmsis-device-wb** (CMSIS device headers + Cortex-M4 startup assembly for the STM32WB series — no GCC linker script shipped, same gap as cmsis-device-f4) at `~/cmsis-device-wb`: `git clone https://github.com/STMicroelectronics/cmsis-device-wb ~/cmsis-device-wb`
- **CMSIS_6** (reused from the STM32F4 port — `~/CMSIS_6`, no new clone needed if you have one).
- **TinyUSB** at `~/tinyusb` (reused — no new clone needed if you have one).
- **BTstack** at `~/btstack` (reused from RP2040/nRF52840 — no new clone needed if you have one).
- **STM32CubeWB** (pinned at v1.24.0 — the IPCC mailbox transport-layer source this port vendors from, plus the prebuilt CPU2 "HCI Layer" wireless-coprocessor firmware binary; later tags moved this content to a submodule that no longer covers dual-core WB55) at `~/STM32CubeWB`: `git clone --branch v1.24.0 https://github.com/STMicroelectronics/STM32CubeWB ~/STM32CubeWB`
- **ARM toolchain with newlib**: same `arm-gcc-bin@14` already required for RP2040/nRF52840/STM32F4 — no new install.
- **Swift Embedded ARM toolchain**: same one already required for the other ARM ports — `armv7em-none-none-eabi` has a real stdlib, no dev-snapshot requirement.

### SAMD21 (Seeed XIAO M0) — IN PROGRESS, not hardware-verified yet (see Supported Targets)
- **TinyUSB** at `~/tinyusb`, with the SAMD21 DFP fetched: `cd ~/tinyusb && python3 tools/get_deps.py samd2x_l2x` (reused checkout if you have one from RP2040/nRF52840/STM32F4/STM32WB — just needs this extra `get_deps.py` step for the `hw/mcu/microchip/samd21` device headers).
- **CMSIS_6** (reused from the STM32 ports — `~/CMSIS_6`, no new clone needed if you have one).
- **ARM toolchain with newlib**: same `arm-gcc-bin@14` already required for the other ARM ports — no new install.
- **Swift Embedded ARM toolchain**: same one already required for the other ARM ports — `armv6m-none-none-eabi` (Cortex-M0+, no LDREX/STREX) has a real stdlib on every currently-installed toolchain.

### Linker scripts must keep `.data.rel.ro` in flash

Swift puts value-witness tables and type metadata (e.g. for the `any HIDTransport`/`any KeymapStorage` conformers) in `.data.rel.ro`. The hand-written scripts used to swallow it via `*(.data*)`, copying 0.85-1.3 KB of never-written data into RAM at boot. These are static links with no loader, so the contents are final at link time. The stm32f4, samd21 and stm32wb scripts now place `.data.rel.ro` in flash; nrf52840 does the same through the extra `ports/nrf52840/linker/data_rel_ro_flash.ld` `INSERT` script, because the SDK's `nrf_common.ld` is vendored and not edited. **A new port's linker script must do the same.** The pico-sdk and ESP-IDF scripts were not changed.

**`.got` too.** Swift's stack protector reaches `__stack_chk_guard` through a GOT entry (`R_ARM_GOT_PREL`). On stm32f4 the GOT used to be an orphan section placed at `_edata`, just past the range `Reset_Handler` copies to RAM, so the guard pointer was whatever SRAM held at power-on (nrf52840's startup copies up to `__bss_start__`, so it is fine). The stm32f4, stm32wb and samd21 scripts now put `*(.got .got.plt)` in flash next to `.data.rel.ro`, and `tools/build_all.sh` fails if a target with a flash store has any `.got*` section in RAM.

**Reserve storage with an ASSERT.** A region a runtime store owns (the keymap store on samd21 and stm32f4) is cut out of the linker's flash `MEMORY` and exported as `__smk_keymap_store_start/end`, and the script ends with an `ASSERT` that code and the `.data` load image stay clear of it, so code can never grow into it. The backends read those symbols (`@_extern(c, ...) var`, address only), re-check alignment and range at init, and disable themselves (store returns -1/nil) rather than erase an unexpected address.

**SAMD21's malloc heap sits above the stack.** `samd21g18a_xiao_flash.ld` exports `__smk_heap_start` (= `_estack`) and `__smk_heap_end` (end of RAM), and `ports/samd21/platform/platform_glue.c` supplies a bounded `_sbrk` over them (ENOMEM instead of running off RAM). Before, newlib's heap started at `end` after `.bss` and grew toward the stack, sharing one 8 KB window with it while ~23 KB of RAM above the stack sat unused.

**The stack-protector canary is seeded at boot.** Swift's stack protector checks `__stack_chk_guard`, which newlib-nano defines as a `.bss` word (nm type `B`); on the hand-rolled ARM ports its `__stack_chk_init` constructor is never linked, so the canary used to be a constant 0. On nrf52840 (both boards), stm32f4, stm32wb and samd21, C `main()` now stores `smk_stack_guard_seed()` (Swift, `ports/<port>/StackGuardSeed.swift`, shared mixing in `ports/common/StackGuard.swift`) into it, right after `smk_clock_init()` where there is one (nothing protected is live across the write; `main` is plain C). The low byte is zero (terminator-canary convention) and the value is never 0. Entropy: nrf52840 = 4 bytes of the RNG peripheral (bias correction on, left stopped for the SDC's own use) + FICR DEVICEID + uninitialised SRAM; stm32wb = the RNG (CLK48/HSI48, taken before CPU2 is released so no semaphore: `PWR_CR4.C2BOOT` is checked first and, if a bootloader already released CPU2, the RNG word is skipped and only UID + SRAM are mixed; gated off afterwards) + UID + SRAM; stm32f4 and samd21 have no TRNG, so the value is per-device-unique but **not random** (unique ID mixed with uninitialised SRAM at `end` / `__smk_heap_start`). The RNG waits are bounded (a timeout just drops the RNG word) and listed in `tools/poll_functions.txt`; `tools/build_all.sh` fails if `smk_stack_guard_seed` is not linked. The RP2040 family (pico, pico_w, pico2, pico2_w, smk_kbd_rp2040, ortho60_rp2040) is seeded the same way (`ports/rp2040/StackGuardSeed.swift`, entropy is 64 samples of the ring oscillator's RANDOMBIT register, one per `smkSettleDelay()`, read through swift-mmio; `pico_rand` was tried first but cost 1.4-1.8 KB of flash, which fails the +2 % gate on plain pico/pico2, whereas this costs about 0.6 KB; the ROSC loop is a fixed 64 iterations with no hardware wait; ROSC address differs on RP2350 via the `SMK_IS_RP2350` Swift define). On RP2350 (pico2, pico2_w) `smkTrngMix` also mixes in 6 raw TRNG words (0x400F0000, swift-mmio; pico_rand's capture sequence: debug-control bypass, source enable, ICR clear, wait `TRNG_BUSY` = 0, read `EHR_DATA0..5`). The TRNG is already out of reset (pico-sdk's post-clock resets unreset every peripheral before `main`), so nothing releases it; the wait is bounded and, on a timeout, the ROSC samples alone seed the canary, so it is never weaker than on RP2040. Its wait loop is in `tools/poll_functions.txt` for pico2 and pico2_w. Before that, pico-sdk's crt0 ran newlib's `__stack_chk_init` from `.init_array` (confirmed in the pico build), and since the guard was 0 it set it to the fixed terminator constant `0xFF0A0000`, so the canary there was a constant, not 0 and not random. The gate's `stackguard` check covers these six too; ESP-IDF seeds it with `esp_random()` in a constructor (`esp_system/stack_check.c`), so esp32c6 is fine.

### Swift concurrency is unavailable

`_Concurrency` doesn't ship for the armv6m or riscv32 Embedded targets in Swift 6.4.x, so there is no `async`/`await`, actors or `Sendable` checking anywhere in the firmware; the scan loop is a plain polling loop.

## Build & Flash Commands

### ESP32-C6
```bash
# Source ESP-IDF environment first
. ~/.espressif/v6.0.1/esp-idf/export.sh   # or your own export-esp-idf.sh alias, if you have one

idf.py set-target esp32c6   # one-time target selection
idf.py build                 # compile Swift + C and link
idf.py flash monitor         # flash to device and open serial monitor
```

`sdkconfig.defaults` only fills symbols a local `sdkconfig` lacks, and the git-ignored root `./sdkconfig` is created once and then wins. It predates `CONFIG_FREERTOS_HZ=1000`, so after pulling the key-latency work delete `sdkconfig` and `sdkconfig.old` (they regenerate) and check `grep FREERTOS_HZ sdkconfig` says 1000; a stale 100 builds fine with the default 10 ms scan, but is a build error when `CONFIG_SMK_FAST_SCAN` is on (the 1 ms time constants would otherwise be ~10x off). The size gate no longer reads the root file: `tools/build_all.sh` passes `-DSDKCONFIG=<build dir>/sdkconfig`.

The build compiles Swift via a custom command in `main/CMakeLists.txt` — it auto-discovers the swiftc toolchain from `~/Library/Developer/Toolchains/` or the `SWIFTC_PATH` env var.

### RP2040 / Pico
```bash
export PICO_SDK_PATH=~/pico-sdk

./build_rp2040.sh pico      # plain Pico (USB HID)
./build_rp2040.sh pico_w    # Pico W (USB HID + BLE)
./build_rp2040.sh smk_kbd_rp2040   # RM2 board (USB HID + BLE + RGB)
./build_rp2040.sh ortho60_rp2040   # RM2 board (USB HID + BLE + RGB)
```

ARM-port CMake options (all default to today's behaviour; pass with `cmake -D...` on the build dir): `SMK_LATENCY_TRACE` (off, below), `SMK_BLE_FAST_CONN_PARAMS` (off, BLE-capable ports only: rp2040 family with BLE, nrf52840, stm32wb — request 7.5-15 ms / latency 4 after connect, like ESP32-C6's `CONFIG_SMK_BLE_FAST_CONN_PARAMS`; the granted parameters are logged regardless) and `SMK_EAGER_DEBOUNCE` (on, see "Debounce"). RP2040 family only, both off by default: `SMK_CYW43_SLOW_CLOCK` (CYW43 boards; `CYW43_PIO_CLOCK_DIV_INT=4`, a slower radio SPI clock, for an RM2 layout that is marginal at the default) and `SMK_FLASH_SLOW_CLOCK` (builds a second boot stage with `PICO_FLASH_SPI_CLKDIV=4` instead of 2, for a marginal QSPI flash layout). ortho60_rp2040 also always gets `PICO_XOSC_STARTUP_DELAY_MULTIPLIER=64`.

To compile in the latency trace on an ARM port, configure its build dir with `-DSMK_LATENCY_TRACE=ON` (the `build_*.sh` scripts do not forward extra arguments: re-run `cmake -B <build dir> -DSMK_LATENCY_TRACE=ON` on the existing dir, or add the flag to the script's cmake line); it is off by default and compiled out entirely.

Produces `build_rp2040_<board>/smk_rp2040.uf2`. Flash via BOOTSEL + `picotool load -f ...`

The RP2040 build uses CMake's native Swift support (`enable_language(Swift)`) with the pico-sdk CMake toolchain, auto-discovering swiftc from `~/Library/Developer/Toolchains/` or `SWIFTC_PATH`.

### SAMD21 (Seeed XIAO M0) — IN PROGRESS
```bash
export TINYUSB_PATH=~/tinyusb
export CMSIS_CORE_PATH=~/CMSIS_6

./build_samd21.sh
```

Produces `build_samd21/smk_samd21.uf2`. Flash by double-tapping the XIAO M0's reset pads (mounts an `Arduino` UF2-bootloader volume) and copying the `.uf2` onto it. USB enumeration does not yet work on this target — see Supported Targets above.

### Size conventions (flash/RAM cuts, 2026-11)

- **C/ASM on the hand-rolled ARM ports (nrf52840, stm32f4, stm32wb, samd21) builds at `-Os -ffunction-sections -fdata-sections`** (C/ASM only; Swift flags are its own custom command) and links **newlib-nano** (`--specs=nano.specs` on compile and link). `samd21/platform/platform_glue.c` stays `-O0`: its `dbg_delay` and LED bit-blink probes are timing loops. The RP2040 family defaults `CMAKE_BUILD_TYPE` to `MinSizeRel` (pico-sdk's default was Release `-O3`). That also moves the RP2040 family's **Swift** from `-O` to `-Osize`, because CMake's native Swift support maps MinSizeRel to `-Osize` and the port sets no explicit Swift optimisation flag; it uses nano, and `PICO_PRINTF_SUPPORT_FLOAT/EXPONENTIAL=0`. None of this had been run optimised on hardware before: see the hardware checks in the flash/RAM design spec.
- **BTstack logging is off** (`ENABLE_LOG_INFO/ERROR` removed from the three `btstack_config.h`): no hci_dump backend is ever installed, so the logs were dead weight (10-14 KB per BLE target). To trace BTstack, re-add the two defines and call `hci_dump_init(hci_dump_embedded_stdout_get_instance())` in the port's BLE bring-up. `ENABLE_PRINTF_HEXDUMP` must stay.
- **No Swift `String` on the shipped path** (every target except samd21's deliberate debug probe). `MacroStep.text` holds `[UInt8]`; use `if/else` instead of `kb_log(cond ? "a" : "b")` (a ternary of literals goes through `String.utf8CString`); no interpolation, no `Array("..".utf8)`: spell constants as byte literals. BleHelper's `kbLogRc(msg, rc)` renders its code by hand because a second `@_extern(c, "printf")` signature crashes swiftc IRGen. Check new code with the relocation scan (design spec Appendix B).
- `defaultKeymapBytes` is an `InlineArray<N, UInt8>` (`.rodata`, not SRAM); tests use `defaultKeymapArray`.
- **esp32c6 size overlay (`tools/sdkconfig.size`, opt-in, not in `sdkconfig.defaults`)**: `-Os` for IDF, silent assertions, no `esp_err_to_name` table, NimBLE central/observer/err-name off. Needs the hardware checks (design spec section 7) before being merged into the defaults. Moving Swift `.data.rel.ro` into flash via `main/linker.lf` does NOT work on IDF (its catch-all `*(.data .data.*)` in `.dram0.data` precedes `.flash.rodata`), so it was dropped.

### Gate (all targets) — `tools/build_all.sh`
```bash
tools/build_all.sh --label <name>            # all 12 targets + host tests + size check
tools/build_all.sh --only pico,stm32f4       # subset (comma-separated target names)
tools/build_all.sh --check-polls             # also disassembly-check tools/poll_functions.txt (builds esp32c6 + tools/sdkconfig.battery_idle into build_gate/esp32c6_idle for the IdleProbe check; not size-gated, no table row)
tools/build_all.sh --baseline <label>        # record a baseline row (no size check)
tools/build_all.sh --against <label>         # size-check against a row other than the default
tools/build_all.sh --symbols-baseline        # also copy exported symbols to docs/superpowers/notes/symbols-<t>.txt
```

Clean-builds each of the 12 gate targets (`esp32c6, pico, pico_w, pico2, pico2_w, smk_kbd_rp2040, nrf52840dk, feather_nrf52840, samd21, stm32f4, stm32wb, ortho60_rp2040`) into `build_gate/<target>` (gitignored; never touches your own `build*/` dirs), runs `SMK_HOST_TESTS_ONLY=1 swift test`, records each target's exported symbols to `build_gate/<target>/symbols.txt`, and appends a `flash/ram` row (flash = text+data, ram = data+bss) to `docs/superpowers/notes/swift64-sizes.md`. Without `--baseline` it fails any target more than **+2 %** over the `6.4.2-rm2` row (the previous default was `6.4.2-bonds`; override with `--against <label>`). That row is only meaningful on the pinned SDK versions under Prerequisites. Metric caveats: the gated `ram` is `size -B` data+bss, which understates real SRAM on the RP2040/RP2350 family (pico-sdk's `.data` is flagged READONLY,CODE so it is filed under text) and overstates esp32c6 by 512 KB (`.flash_rodata_dummy` counts as bss); each target's `PASS build` line therefore also prints `sram=` (real static SRAM: ARM sections in 0x2xxxxxxx, esp32c6 `.dram0.*`), informational only. `--esp-size` also builds esp32c6 with the opt-in `tools/sdkconfig.size` overlay and records an informational `<label>-esp-size` row. Exits non-zero on any build, test, size or poll failure; per-target logs are `build_gate/<target>.log`. A full run takes a long time — run it in the background and read its output.

## Architecture

### Swift ↔ C Boundary

- `Sources/smk/Bridging.h` — C headers imported into Swift; declares all C functions callable from Swift
- Swift calls C through the target's bridging header (Bridging.h / `ports/*/BridgingHeader.h`) wherever that header already declares the function (e.g. `vTaskDelay`, `kb_log`, the NVS API); `@_extern(c, "fn_name")` is used only for functions no imported header declares (most port-specific SDK bindings, fixed-argument `printf`)
- Swift uses `@c` (the stable spelling, SE-0495; formerly `@_cdecl`) to expose functions to C — e.g. `@c func app_main_swift()` is the entry point. Plain `@c` exports the Swift name as-is; `@c(c_name)` is used only where the C name differs from the Swift function name (`@c(init_ble_hid) func initBleHidSdc()`)
- `Sources/components/kb_main.c` contains `app_main()` which calls `app_main_swift()`

**MMIO goes through swift-mmio registers (`third_party/swift-mmio`, wired by `cmake/SwiftMMIO.cmake`), never `UnsafeMutablePointer.pointee`.** `.pointee` is not a volatile access: LLVM deleted empty-bodied register polls and the matrix settle loop, and store-forwarded read-backs, on real builds (found by disassembly). swift-mmio's `read()`/`write`/`modify` are volatile, so empty poll bodies are correct. `tools/build_all.sh --check-polls` disassembles the functions listed in `tools/poll_functions.txt` and fails if a poll loop vanished — add every new poll there. Two entry forms: `target:function[#N]` requires at least N (default 1) **distinct real loops** in the function, counted by `tools/poll_loops.awk` (shared by the gate and by a fixture self-test): a backward conditional branch counts, and a backward plain `b`/`j` counts only if walking forward from its target the first control transfer that is not a call is a conditional branch (a top-tested loop whose exit tests are forward branches ends in an unconditional back edge, as `smk_stm32wb_hsem_lock` does, with a Thumb IT-conditional `popcs` as its exit; a backward `b` to a shared return block is not a loop). Distinct means distinct back-edge targets. Give `#N` to a function with several loops so deleting the guarded one fails the entry: `smk_now_us` on the Cortex-M4 ports (`#2`: the retry loop and the CYCCNT-fallback retry loop; samd21 has only one), nRF `smk_stack_guard_seed` (`#2`: RNG VALRDY wait plus the 4-byte mixing loop), and the clock-init and uart-init functions (`#N` = their poll count). `tools/poll_check_fixtures/run.sh` runs the counter on saved objdump text (real trimmed disassembly and hand-written Thumb/RISC-V snippets, seconds, no firmware build); run it after touching the awk. The other form, `target:function>callee`, requires a call or tail call to `callee`, matched by address (so mangled `$e...` names work on ARM, and the RISC-V `auipc`+`jalr`/`jr` pair is matched via objdump's `# <addr>` annotation). Names are exactly as `nm` prints them — note the mangler's substitutions, e.g. `smkSettleDelay` is `$e9smk_swift0A11SettleDelayyyF`, not `...14smkSettleDelay...`. Two swift-mmio 0.1.1 gotchas, both hit during the conversion: a multi-bit field's `as:` type must have exactly the field's bit width (a 2-bit field projected `as: UInt32.self` compiles and then traps on every access) — leave multi-bit fields unprojected and use `.raw.<field>`; and a trailing `// comment` on a macro-annotated field line is spliced into the `@Register` expansion and breaks it — put the comment on its own line above. Register types must keep the old access width (an 8-bit register stays a `@Register(bitWidth: 8)`), and `RegisterArray` subscripts are bounds-checked, so an out-of-range index traps rather than writing a wild address.

### Shared Swift Sources (`Sources/smk/`) — compiled for ALL targets

| File | Responsibility |
|---|---|
| `Main.swift` | Entry point, main scan loop, board config JSON literals, boot/keymap-store wiring, `app_main_swift` — calls into SMKCore for the actual scan-cycle logic |
| `KeyMatrix.swift` | `KeyMatrix` (GPIO scan) |

### Hardware-Independent Sources (`Sources/SMKCore/`) — compiled for ALL targets, host-testable

Same flat-file-compilation treatment as `Sources/smk/` — no module boundary in the real build. These files have zero hardware/`@_extern` calls, so `Package.swift` also exposes them as a real `SMKCore` library target for host-side testing (`swift test`, no ESP-IDF/pico-sdk needed). See `docs/superpowers/specs/2026-08-09-host-unit-tests-design.md`.

**A new file here is invisible to the embedded builds until it is listed in all six build files that enumerate SMKCore sources explicitly** — `main/CMakeLists.txt` plus `ports/{rp2040,nrf52840,samd21,stm32f4,stm32wb}/CMakeLists.txt`. `Package.swift` needs no change, since its `SMKCore` target globs the directory — which is exactly the trap: a missing CMake entry still passes `swift test` and only surfaces as a link failure on real hardware. `KeymapBinary.swift`, `AsciiKeycodes.swift`, `MacroPlayer.swift`, and `DefaultKeymapGenerated.swift` (see below) are the four files the binary-keymap-format work added to all six lists together — a template for what "new SMKCore file" actually means in practice. `ScanTiming.swift`, `ReportQueue.swift` and `LatencyTrace.swift` (the key-latency work) were added the same way.

| File | Responsibility |
|---|---|
| `Modifier.swift` | Modifier-key bit-flag enum |
| `Debounce.swift` | `DebouncedMatrix` + `DebouncePolicy` — per-key debounce: `.symmetric(samples: 5)` (default) or `.eager` (2-sample press, 5-sample release, 5-sample lockout); see "Debounce" under Key Architectural Patterns |
| `ScanTiming.swift` | `smkScanPeriodUs`/`smkScanPeriodMs`, `smkScans(forMs:)`, the wall-clock constants (reset hold, battery poll, macro minimum hold), the BLE connection-parameter constants (`smkBleConn*`), `ScanPacer`, and `formatBleConnLine` |
| `ReportQueue.swift` | 8-entry FIFO of `HIDReport`s for transports that deliver one report per connection event (BTstack); overflow drops the oldest so the newest (final key state) survives |
| `LatencyTrace.swift` | the pure statistics + formatter behind `SMK_LATENCY_TRACE` |
| `ConnectionMode.swift` | wired/bluetooth toggle |
| `HIDReport.swift` | HID report byte-building |
| `Config.swift` | the board's GPIO matrix, built from a decoded payload header (`Config(payload:)`) |
| `LayerEngine.swift` | keymap loading (binary payloads only), layer state, action resolution. Holds `KeyAction`/`Modifier` `fromCString` — the token *grammar*. The key *vocabulary* it dispatches into lives in `KeyCodesGenerated.swift` |
| `KeymapBinary.swift` | **the binary keymap decoder.** Takes its input as a `Span<UInt8>` and throws `KeymapDecodeError` via typed throws (`throws(KeymapDecodeError)`, no existential error box); every truncated prefix of a valid payload throws rather than trapping. `decodeKeymapPayload` turns a version-2 binary payload (see "Binary Keymap Payload Format" below) into a `KeymapPayload` of layers/macros; `encodeCell`/`decodeCell` are the two-byte cell codec. One of three implementations of this format that must be kept in lockstep — see below |
| `KeyCodesGenerated.swift` | **GENERATED — do not edit.** `KeyCode` enum, its HID-usage `rawValue`, and `fromCString`. Produced by `./generate_keycodes.sh` from `keycodes.json`, which is the single source of the key vocabulary for this repo *and* smk_configurator. Adding a key means editing the manifest and re-running the script, then committing the regenerated file in **both** repos (same pattern as `generate_ble_uuids.sh`). The configurator's `KeyVocabularyTests` pins the agreement by HID usage |
| `DefaultKeymapGenerated.swift` | **GENERATED — do not edit.** `defaultKeymapBytes: InlineArray<N, UInt8>` (a `.rodata` blob, consumed through `.span`) for this board, pre-encoded in the version-2 binary payload format (`KeymapBinary.swift`'s `decodeKeymapPayload`) — a `#if` chain over the `SMK_BOARD_*` flags, one payload per board, `smk_kbd` as the `#else`. Produced by `./generate_default_keymap.sh` from `boards/*.json` (plus `keymap.json` for the three boards using `layersFrom`) and `keycodes.json` (HID usages come from the same manifest `generate_keycodes.sh` reads — not hardcoded). **The same run also rewrites `Tests/SMKCoreTests/BoardPayloadsGenerated.swift`** — commit both or the round-trip test runs against a stale fixture. `KeymapBinaryTests`' `compiledDefaultKeymapRoundTrips` pins the generator against the decoder |
| `AsciiKeycodes.swift` | maps a printable-ASCII byte to the HID keystroke (usage + shift) that types it, for a macro's "type this text" step. Assumes US QWERTY on the host — see "Binary Keymap Payload Format" below for why it can't be generated from `keycodes.json` |
| `HIDReportMap.swift` | BLE HID-over-GATT keyboard report map, shared by `Sources/smk/BleHelper.swift` (esp_hidd) and `ports/common/BleHidGatt.swift` (BTstack). Hoisted out of those two files, which held byte-identical copies. Declares the keycode array's Logical/Usage Maximum as 255 — it was 101 (`application`), which silently excluded every usage above it |
| `LEDChainMapping.swift` | serpentine row/col -> RGB chain-position mapping |
| `KeyEventProcessing.swift` | press/release edge detection, layer toggle/momentary add-remove, connection-toggle decision, HID report assembly — the scan loop calls this once per cycle |
| `MacroPlayer.swift` | plays one macro back as HID reports, advanced once per scan tick by the same main loop that calls `KeyEventProcessing.swift` — see "Binary Keymap Payload Format" below for its timing/ownership rules |
| `Logging.swift` | host-only `kb_log` no-op shim (not compiled into the embedded build) |
| `KeymapFrame.swift` | shared keymap-store frame format: CRC32 + 11-byte header pack/unpack, extracted from what were three duplicated per-target copies |
| `IdlePolicy.swift` | active/idle mode tracking for the ESP32-C6 idle scan (`IdlePolicy`, plus wrap-safe `idleTickReached`/`idleTicksUntil` tick-deadline helpers); time is injected as FreeRTOS ticks. **An exception to the six-lists rule**: referenced only from `#if SMK_TARGET_ESP32C6` code, so only `main/CMakeLists.txt` lists it (the other five lists would just add dead code); `Package.swift` globs it for host tests |
| `FlashKeymapStore.swift` | `FlashBackend` protocol (region size, erase/program unit, memory-mapped `withContents`, `erase`, `program`), `FlashKeymapStore<Backend>` (a `KeymapStorage` over any backend: RAM stage, CRC on COMMIT, erase only the non-blank units, program the payload then the magic unit last, read back and compare, best-effort erase on failure; stage released after COMMIT) and `FlashBankPair<Backend>` (two equal banks with bounds/alignment checks, for BTstack's `hal_flash_bank_t`: stm32wb and nrf52840dk). Host-tested against `Tests/SMKCoreTests/NorFlashFake.swift`, including an exhaustive power-loss/torn-write sweep. **The second exception to the six-lists rule**: listed only in the five ports that use it (`ports/{nrf52840,rp2040,samd21,stm32f4,stm32wb}/CMakeLists.txt`; esp32c6 keeps its NVS store), same reasoning as `IdlePolicy.swift`; `Package.swift` globs it |
| `NvmcWorkPlan.swift` | how one nRF52840 NVMC erase or program run splits into short steps (an erase page = 85 one-ms partial-erase pulses; a program run = slices of up to 16 words), a pure function of a step index, host-tested by `NvmcWorkPlanTests`. **Third exception to the six-lists rule**: listed only in `ports/nrf52840/CMakeLists.txt`; `Package.swift` globs it |
| `AutoConnection.swift` | automatic USB/Bluetooth choice for the RM2 boards: `AutoConnection` (USB when the host has mounted the board and isn't suspended, else Bluetooth; `toggle_conn` pins the choice until power-off), plus `smkReleaseTarget`/`smkReleaseShouldRetry` (on a switch with keys held, send a key-up on the old link, retrying while a USB host is still live, at most `smkReleaseMaxRetries` = 50 times). Used under `#if SMK_AUTO_CONNECTION` in `Main.swift`. **Fourth exception to the six-lists rule**: listed only in `ports/rp2040/CMakeLists.txt`, for the RM2 boards; `Package.swift` globs it |
| `KeymapProtocol.swift` | shared BEGIN/CHUNK/COMMIT/ERASE (and CAPS) packet dispatch for the runtime keymap upload protocol, transport-agnostic; storage is injected as `any KeymapStorage` (tests pass a `FakeKeymapStorage`), so it is host-testable |
| `KeymapStorage.swift` | `KeymapStorage` protocol (`load(into:)` / `erase` / `beginWrite` / `writeChunk` / `commit`) — the runtime keymap store's interface. One conformer per target, picked by which store file the target compiles, each exported as `platformKeymapStorage`: `NVSKeymapStorage` (`Sources/smk/KeymapStoreNVS.swift`), `FlashKeymapStore<RP2040FlashBackend>` (`ports/rp2040/FlashBackend.swift`), `FlashKeymapStore<SAMD21FlashBackend>` / `FlashKeymapStore<STM32F4FlashBackend>` (`ports/{samd21,stm32f4}/FlashBackend.swift`), `FlashKeymapStore<STM32WBFlashBackend>` (`ports/stm32wb/FlashBackend.swift`), `FlashKeymapStore<NrfFlashBackend>` (`ports/nrf52840/FlashBackend.swift`, both nRF boards). No `StubKeymapStorage` is left anywhere; only the esp32c6 conformer differs (NVS, not flash). The old free `smk_keymap_load/erase/begin_write/write_chunk/commit` functions are gone |
| `HIDTransport.swift` | `HIDTransport` protocol (`send(_ report:) -> Bool`: `true` = accepted or deliberately dropped, `false` = transport busy, so the scan loop does **not** record the report as sent and offers the then-current one again next scan; a TinyUSB `tud_hid_n_ready` miss is the case) plus `TransportRouter`, which sends a report to the BLE or wired transport by `ConnectionMode` (a missing transport is a no-op returning `true`). Each target defines `makeBleTransport()` / `makeWiredTransport()` exactly once, both returning `(any HIDTransport)?` and running that link's init: wired in `Sources/smk/WiredHidUart.swift` (CH9350) and each `ports/*/UsbHid.swift`; BLE in `Sources/smk/BleHelper.swift` (NimBLE), `ports/common/BleHidGatt.swift` (BTstack; nil on feather_nrf52840), and `makeBleTransport() -> nil` in `ports/rp2040/BleHidPicoW.swift`'s `#else` (plain Pico/Pico 2 — replacing its former Swift no-op `init_ble_hid`/`send_keyboard_report` stubs), `ports/samd21/UsbHid.swift` and `ports/stm32f4/UsbHid.swift` (the C `init_ble_hid`/`send_keyboard_report` stubs in those ports' `platform_glue.c`, and their BridgingHeader prototypes, are deleted) |
| `LEDChain.swift` | `LEDChain` protocol (`count`/`setPixel`/`flush`/`clear`) that `RGBLighting` drives. `makeLEDChain(gpio:count:)` exists only on ESP32-C6 (`RMTLEDChain`, `LedStripDriverRMT.swift`) and the RM2 boards smk_kbd_rp2040 / ortho60_rp2040 (`PIOLEDChain`, `LedStripDriverPIO.swift`); never nil today, since neither driver's init reports failure |
| `KeyBitset.swift` | `KeyBitset`, one bit per matrix position in an `InlineArray<8, UInt32>`, plus `smkMaxMatrixPositions = 256` (the board matrix cap; `decodeKeymapPayload` rejects larger). Scan/debounce state lives in inline storage, no per-tick heap allocation |
| `LedPixelBuffer.swift` | shared SK6812/WS2812 pixel-buffer logic: LED-count clamping and GRB wire-order packing, used by both RGB drivers |

Run the test suite: `SMK_HOST_TESTS_ONLY=1 swift test`. `Package.resolved` is intentionally untracked (`.gitignore`'d): with `SMK_HOST_TESTS_ONLY=1`, `swift-mmio` isn't a dependency at all (see `Package.swift`), so a host-only resolve pins nothing meaningful and would just churn the file on every run.

### Platform-specific GPIO (`GPIORegisters.swift`)

Each target provides its own `GPIORegisters.swift` with the **same** `outSet`/`outClear`/`input` API (bit = GPIO number), backed by a swift-mmio `@RegisterBlock` (see `ports/stm32f4/GPIORegisters.swift` for the reference shape):

| Target | File | Base address |
|---|---|---|
| ESP32-C6 | `Sources/smk/GPIORegisters.swift` | `0x60091000` |
| RP2040 / RP2350 | `ports/rp2040/GPIORegisters.swift` | `0xD0000000` (SIO — identical register layout on both chips) |
| nRF52840 | `ports/nrf52840/GPIORegisters.swift` | `0x50000000` (P0 GPIO port only — pins 0–31; P1/pins 32–47 unused, this board's matrix fits within P0) |

### ESP32-C6-only Swift Sources (`Sources/smk/`)

Compiled only into the ESP32-C6 build (`main/CMakeLists.txt`'s `swift_srcs`) — RP2040 backs the same function names with its own C, reached from `Main.swift` through each port's bridging-header prototypes (and `KeyMatrix.swift`'s guarded `@_extern(c, "init_keyboard_pins")`):

| File | Responsibility |
|---|---|
| `GPIOInit.swift` | `init_keyboard_pins()` — configures rows/columns as push-pull output vs. pull-up/pull-down input depending on the `colsAreDriven` flag, by calling straight into the ESP-IDF gpio driver (`gpio_reset_pin`/`gpio_set_direction`/etc. via `@_extern(c, ...)`) |
| `SmkConfig.swift` | `smk_has_wired_bridge()` / `smk_default_mode_is_wired()` / `smk_has_rgb_backlight()` / `smk_rgb_gpio()`, backed by `main/Kconfig.projbuild` via Swift-level `#if SMK_HAS_WIRED_BRIDGE`/etc. flags that `main/CMakeLists.txt` derives from the matching `CONFIG_SMK_*` CMake variables — lets `idf.py menuconfig` pick the boot-default connection mode and whether wired HID/RGB hardware exists on the board |
| `BatteryMonitor.swift` | `initBatteryMonitor()` / `pollBatteryLevel()` — VBAT percentage estimate from the IO4/ADC1_CH4 divider, reported via `smk_ble_set_battery_level()` (in `BleHelper.swift`, see below). Fully Swift including the `adc_oneshot`/`adc_cali` driver setup (the former `battery_adc.c` is deleted): the driver's config structs come in through Bridging.h's `esp_adc/*.h` imports, so the ClangImporter provides the real layouts. |
| `BleHelper.swift` | **full** Swift port of the former `ble_helper.c` (deleted): event callback, host task, `send_keyboard_report()`, `smk_ble_set_battery_level()`, `kb_log`, and now also `init_ble_hid()`/advertising — NimBLE's bitfield-heavy `ble_hs_adv_fields`/`ble_hs_cfg` come in through Bridging.h's NimBLE header imports, so their 1-bit flags are ClangImporter computed properties with header-derived packing (no hand-mirrored layouts). |
| `IdlePower.swift` | everything behind `CONFIG_SMK_IDLE_SCAN` (compiled to nothing when off): FreeRTOS tick helpers (`smkFreeRtosTicks(ms:)` -- not `smkTickMs`, which is an ARM-port global), `IdleProbe.anyKeyPressed` (all columns high, one row read), the BLE idle peripheral-latency request (`smkBleSetIdleLatency`, uses `smkBleConnHandle` from `BleHelper.swift`'s GAP listener, changes latency only, never the interval), and under `SMK_PM_DFS`/`SMK_PM_LIGHT_SLEEP` the `esp_pm_configure` call, the CPU-max/no-light-sleep PM locks (held while active) and the row-interrupt light-sleep wake path. See `docs/superpowers/specs/2026-11-16-smk-kbd-battery-design.md` |
| `WiredHidUart.swift` | Swift port of the former `uart_init.c` — UART1 init (TX:16, TX-only) and the CH9350L wired HID bridge via `send_wired_report()`; `Ch9350Transport` and `makeWiredTransport()` (nil unless `smk_has_wired_bridge() != 0`) |
| `KeymapStoreNVS.swift` | runtime keymap store (ESP32-C6, NVS-backed; conformer `NVSKeymapStorage`) — Swift port of the former `Sources/components/smk_keymap_store.c`; frame/CRC logic itself lives in `KeymapFrame.swift`, shared with RP2040 |
| `LedStripDriverRMT.swift` | SK6812MINI-E per-key RGB chain driver (RMT-based) — Swift port of the former `led_strip_driver.c` AND the former `led_strip_encoder.c` (both deleted): the custom RMT encoder's 3-function-pointer vtable is a verified Swift mirror, its ISR-context encode/reset callbacks are `@section(".iram1.*")`-placed to match `CONFIG_RMT_ENCODER_FUNC_IN_IRAM` (stable `@section`, no feature flag) |

### smk_kbd board (ESP32-C6-MINI-1)

`boards/smk_kbd.json` — the `#else` board of the generated keymap, and the one every build without an `SMK_BOARD_*` flag gets — targets this specific board (59-key, 5×12, BLE + Li-ion + USB-C charging, no wired-HID bridge, no per-key RGB). GPIO map, straight from the PCB project's README (source of truth for pin assignments):

| Function | GPIO |
|---|---|
| ROW0–ROW3 (sense, pull-down) | IO0–IO3 |
| ROW4 (sense, pull-down) | IO5 |
| COL0–COL11 (strobe, push-pull) | IO6, IO7, IO8, IO14, IO15, IO18, IO19, IO20, IO21, IO22, IO23, IO17 |
| VBAT sense (÷2 divider) | IO4 / ADC1_CH4 — read by `BatteryMonitor.swift` via `adc_oneshot` (see below) |
| USB D−/D+ (native, flashing only) | IO12/IO13 |
| BOOT / RESET | IO9 / EN |

Row 4 is irregular: 5 keys (cols 0–4), one 2U key (col 5), no switch at col 6, then 5 more keys (cols 7–11) — 59 physical keys over the 60-position matrix.

Battery-voltage ADC reading is polled roughly every 20 seconds from the main scan loop (with `SMK_IDLE_SCAN`: a tick deadline, 20 s active / 60 s idle, notifying only on change plus every 10th poll; see the Kconfig section and the battery design spec for idle-power work and its measurement procedure) and reported via the BLE HID Battery Service (`esp_hidd_dev_init()` creates this GATT service internally — `smk_ble_set_battery_level()` in `BleHelper.swift` just feeds it data). The ADC reading itself is calibrated via `adc_cali_*` (curve-fitting scheme, using this chip's factory eFuse-burnt constants — falls back to a nominal raw/4095×3300mV conversion if that scheme isn't available on a given chip revision), so the mV reading is trustworthy without a per-board multimeter check. The mV→percentage conversion is still a rough single-cell Li-ion linear approximation (4200mV=100%, 3300mV=0%), not a calibrated discharge curve — that would need real charge/discharge logging from a physical board, not just an accurate instantaneous voltage. Not yet verified against a real board.

### C Sources (`Sources/components/`) — ESP32-C6 only

| File | Responsibility |
|---|---|
| `kb_main.c` | `app_main()` C entry point; Unicode linker stubs for Embedded Swift — **the only C file left in the ESP32-C6 target** |

Everything else that used to live here — GPIO pin configuration, Kconfig-backed board config, the UART wired-HID bridge, the RGB LED strip driver + its RMT encoder, the keymap store, the battery ADC setup, and the entire NimBLE BLE HID glue (`gpio_init.c`, `smk_config.c`, `uart_init.c`, `led_strip_driver.c`, `led_strip_encoder.c`, `smk_keymap_store.c`, `battery_adc.c`, `ble_helper.c`) — is now plain Swift; see "ESP32-C6-only Swift Sources" above.

### Board Configuration (Kconfig)

`main/Kconfig.projbuild` adds a "SMK Keyboard Configuration" menu (`idf.py menuconfig`):
- `SMK_HAS_WIRED_BRIDGE` (default **off**) — only enable if the board actually has a CH9350 bridge chip.
- `SMK_DEFAULT_CONNECTION_MODE` (Bluetooth / Wired, default **Bluetooth**) — boot-time default; forced to Bluetooth regardless of this setting if `SMK_HAS_WIRED_BRIDGE` is off.
- `SMK_HAS_RGB_BACKLIGHT` (default **off**) — opt-in per-key RGB backlight; enable only if you've wired an SK6812MINI-E/WS2812 chain yourself (the stock board hasn't got one).
- `SMK_RGB_GPIO` (default **16**, the PCB's one documented spare pad) — only shown when RGB is enabled; firmware checks it against the matrix pins at boot and disables the chain (with a log warning) rather than silently breaking scanning if they collide.
- `SMK_FAST_SCAN` (default **off**) — 1 ms scan period with eager-press debounce instead of the 10 ms / symmetric-5 default (needs `CONFIG_FREERTOS_HZ=1000`, which `sdkconfig.defaults` sets). Hardware-unverified, hence off.
- `SMK_BLE_FAST_CONN_PARAMS` (default **off**) — request a 7.5-15 ms BLE connection interval with peripheral latency 4 after connecting. The GAP listener in `BleHelper.swift` is always registered (it stores `smkBleConnHandle` and logs the granted `BLE conn: itvl=...`); only the request is gated.
- `SMK_LATENCY_TRACE` (default **off**) — scan-period / press-latency self-timing log (see "Latency trace").

- `SMK_IDLE_SCAN` (default **off**, EXPERIMENTAL) — after `SMK_IDLE_AFTER_MS` (3000) with no key activity the main loop stops the 12-column scan and probes "any key down" with one read every `SMK_IDLE_PROBE_MS` (4); also turns the battery poll into a tick deadline (20 s active / 60 s idle) and the battery notification change-only (refresh every 10th poll). Leaving idle resyncs the scan pacing (`smk_scan_resync()`, so `xTaskDelayUntil` re-seeds and waits a full period), and with light sleep clears a stale row-interrupt notification. A refused BLE idle-latency restore (`ble_gap_update_params` rc != 0, e.g. EALREADY) leaves the idle state applied and is retried from the main loop at most every 100 ms (`smkBleIdleLatencyRetry`); disconnect resets it.
- `SMK_BLE_IDLE_LATENCY` (default **0** = leave the link alone) — peripheral latency to request while idle (`max(link's latency, this)`; interval untouched).
- `SMK_PM_MODE` (None / DFS / LIGHT_SLEEP, default **None**, EXPERIMENTAL, depends on `SMK_IDLE_SCAN`) — ESP-IDF power management. DFS = 160/40 MHz; LIGHT_SLEEP adds tickless idle, BLE modem sleep (main-XTAL low-power clock: no 32 kHz crystal is possible, its pins are matrix rows) and `ESP_PHY_MAC_BB_PD` (bt.c `#error`s without it), with a row-interrupt wake. While a key was recently active the PM locks pin the CPU at 160 MHz with no sleep, so scanning is unchanged. **Light sleep disables USB-Serial-JTAG** (C6 hardware limit): by default (`SMK_PM_LIGHT_SLEEP_ALLOW_USB` off) the chip never light-sleeps while a USB host is attached; with it on, recover a board that stops enumerating via BOOT (IO9) + RESET (EN), release BOOT, flash. Light sleep requires every matrix pin to opt out of the tickless-idle GPIO disable (`gpio_sleep_sel_dis`) -- without it wake-on-key silently never fires.
- Measurement/bisect builds: `tools/sdkconfig.battery_{off,off_latency,idle,dfs,light,light_usb}` overlays, built with `idf.py -B build_battery_<x> -DSDKCONFIG=build_battery_<x>/sdkconfig "-DSDKCONFIG_DEFAULTS=sdkconfig.defaults;tools/sdkconfig.battery_<x>" -DIDF_TARGET=esp32c6 build`. Only the default config is in the gate; the overlays are built by hand (the idle probe symbol `$e9smk_swift9IdleProbeV13anyKeyPressed16leaveColumnsHighS2b_tF` exists only in an `SMK_IDLE_SCAN` build, so `tools/build_all.sh --check-polls` builds `tools/sdkconfig.battery_idle` into `build_gate/esp32c6_idle` and checks it there (`esp32c6_idle:` entries in `tools/poll_functions.txt`)). Measurement procedure and hardware checks H1-H10: the battery design spec.

### Key Architectural Patterns

**Matrix scan loop** (in `Main.swift`/`KeyMatrix.swift`): direction depends on `matrix.colsAreDriven` in the JSON config, since different boards wire the diodes/strobe direction oppositely:
- `colsAreDriven: false` (RP2040 boards): rows are strobed LOW one at a time (push-pull outputs, idle HIGH), columns are read as inputs with pull-ups (idle HIGH, reads `0` = pressed).
- `colsAreDriven: true` (ESP32-C6 **smk_kbd** board — its matrix is COL2ROW, diode anode at the column/switch side): columns are strobed HIGH one at a time (push-pull outputs, idle LOW), rows are read as inputs with pull-downs (idle LOW, reads `1` = pressed).

After each strobe, `scan()` calls `smkSettleDelay()` before sampling: a **time-based** ~5 µs wait (`smkMatrixSettleMicros` in `KeyMatrix.swift`), because what it waits out is the internal pull resistor's RC recovery of the sensed lines (~0.5–1.6 µs), which doesn't scale with CPU speed. Each target implements it in its own `GPIORegisters.swift`: ESP32-C6 calls ROM `esp_rom_delay_us`, the RP2040 family calls pico-sdk `busy_wait_us_32` (1 µs timer granularity, so 4–5 µs), and nRF52840/STM32F4/STM32WB/SAMD21 spin `micros * MHz / 2` volatile GPIO reads (sized for ≥2 cycles/iteration; the real loop is ldr/adds/bcc, ≥4 cycles). It replaced a 50-iteration read loop whose duration varied ~25x by target and was ~0.33–0.4 µs on RP2040/RP2350 — too short, so ghost presses were likely. `--check-polls` pins both the call from `scan()` (all 12 targets) and each delay loop/SDK call. It is `@inline(never)` so it stays a checkable symbol — keep it that way.

**Scan clock and pacing** (`Sources/SMKCore/ScanTiming.swift`, design: `docs/superpowers/specs/2026-11-16-key-latency-design.md`). The loop ends in `smk_scan_idle()`, which each platform implements: ESP32-C6 (`SmkConfig.swift`) sleeps with `xTaskDelayUntil` (drift-free; the delay in ticks is derived from the real `CONFIG_FREERTOS_HZ`, which `sdkconfig.defaults` sets to 1000), and every ARM port runs `ports/common/ScanIdle.swift`: one `smk_platform_poll()` pass (USB, BLE transport poll; C in each port's `platform_glue.c`, Swift in `ports/rp2040/PlatformConfig.swift`), then a spin on `smk_now_us()` through a wrap-safe `ScanPacer` (a late scan keeps the rate, a very late one resyncs, never a catch-up burst). The clock is `time_us_64()` on the RP2040 family, `esp_timer_get_time()` on ESP32-C6, and `ports/common/SysTickClock.swift` on nRF52840/STM32F4/STM32WB/SAMD21 (SysTick 1 ms interrupt plus the down-counter; all state read through swift-mmio so the retry loop in `smk_now_us` is volatile; SysTick is set to the lowest exception priority so it cannot preempt MPSL; each port's `main()` calls `smk_systick_start()`; `smkCpuMHz` in each `GPIORegisters.swift` is shared with the settle delay). `smkScanPeriodUs` is **1000** on every ARM target and **10000** on ESP32-C6 unless built with `CONFIG_SMK_FAST_SCAN=y` (default off: smk_kbd's default loop is still 10 ms and the symmetric 5-sample debounce, just paced by `xTaskDelayUntil`). Everything wall-clock derives from it: macro `tickMs`, `smkScans(forMs:)` for the factory-reset hold (`smkFactoryResetHoldMs`, 1 s) and the ESP32-C6 battery poll (`smkBatteryPollIntervalMs`, 20 s). Consequence on RP2040: the reset hold is now a real 1 s (was ~0.1 s) and macros run their written duration (they used to run ~10x fast).

The gate also fails, on samd21, stm32f4, stm32wb, nrf52840dk and feather_nrf52840, if `StubKeymapStorage` is still linked, if any `.got*` section sits in RAM, or if `__smk_keymap_store_start` is not at its documented address (`0x3F000` samd21, `0x08004000` stm32f4, `0x0806F000` stm32wb, `0xFF000` nrf52840dk, `0xF3000` feather_nrf52840). On stm32wb it also fails unless `NMI_Handler` is a strong definition (`nm` type `T`); on stm32wb and nrf52840dk unless `btstack_tlv_flash_bank_init_instance` is linked; and on feather_nrf52840 if any `mpsl_timeslot_*` or BTstack bond-TLV symbol is linked (it has no BLE and must use the direct NVMC path).

The gate also fails unless `SysTick_Handler` is a strong definition (`nm` type `T`, not the startup file's weak `W`) in nrf52840dk, feather_nrf52840, stm32f4, stm32wb and samd21.

**SysTick clock compensation (F4).** On the Cortex-M4 ports (nrf52840dk, feather_nrf52840, stm32f4, stm32wb) the ISR no longer adds 1: `smk_systick_start()` enables DEMCR.TRCENA and DWT CYCCNT (swift-mmio; the M4 DWT has no lock register; if CYCCNT does not count, the ISR falls back to +1), and `SysTick_Handler` credits `smkCreditMs(now: CYCCNT, last: smkLastCyc, cyclesPerMs: smkCpuMHz * 1000)` whole milliseconds, advancing `smkLastCyc` by exactly that many `cyclesPerMs` (remainder kept, so no drift, no double count, never backwards; an early interrupt credits 0). `smk_now_us()` is `ms * 1000 + (CYCCNT - smkLastCyc) / smkCpuMHz` (`smkMicros`, read as a consistent triple with a retry loop on `ms`), exact and monotonic even while a tick is overdue, and `smk_now_ms()` the same through `smkMillis`. After any stall (a 300 ms stm32f4 sector erase, stm32wb PRIMASK page erases) the next tick credits the true elapsed ms. Bound: CYCCNT is 32-bit, so more than 2^32 cycles between two ISR credits (67 s at 64 MHz, 45 s at 96 MHz, 134 s at 32 MHz) would alias; `smkCpuMHz` must equal the real core clock (64 nrf52840, 96 stm32f4, 32 stm32wb, all checked against their clock setup). The arithmetic is host-tested in `ScanTimingTests`. **samd21 (Cortex-M0+, no DWT) is unchanged** (`#if SMK_TARGET_SAMD21` keeps the old path and references no DWT) and still loses time as described next. Nothing on these ports sleeps today (the scan idle spins; stm32wb's SEV/WFE pair only clears the event flag). If a WFI/WFE idle is added later, this needs revisiting: in Sleep mode SysTick keeps running (it is what wakes the core) while CYCCNT may stop with the core clock, and slept time would then be credited as 0 ms instead of being counted. Hardware still has to confirm CYCCNT counts on all three chips and that clock catch-up after a real erase is right.

**On samd21 (and in the fallback path) the SysTick ms clock loses time if interrupts stay masked for more than 1 ms.** The ISR only increments `smkTickMs`; if a second tick comes due while the first is still pending, only one is recovered (PENDSTSET stays a single pending bit), and `smk_now_us()` corrects for exactly one late tick. Acceptable today because the longest IRQ-off sections on these ports are all short: BTstack's `hal_cpu_disable_irqs()` pairs (nrf52840 `ble_hid_sdc.c`, stm32wb `ble_hid_wb.c`) around run-loop list/timer edits, ST's `stm_list.c` `LST_*` and `HwIpcc.swift` `criticalSection` PRIMASK pairs (a few instructions each), and SAMD21's `armv6m_atomics.c` PRIMASK atomics. The flash-backed stores (samd21, stm32f4, nrf52840) mask no interrupts either, but the core stalls on its own flash fetches for the whole erase or program, which has the same effect on the clock: a stall of d ms loses about max(0, d - 1) ms of `smkTickMs`. Estimated COMMIT cost (hardware checks H3/H6/H7 will replace the estimates): stm32f4 a 16 KB sector erase of hundreds of ms plus ~10-30 ms of programming, losing about the erase time; samd21 up to 16 row erases plus 64 page writes for a full 4096-byte frame (datasheet ms-scale each), losing about the sum of (op - 1 ms); stm32wb a 22 ms page erase and ~82 us per double word, each under PRIMASK (one unit at a time, so every IRQ-off window is that long and the clock loses about 21 ms per erased page, plus any wait for CPU2's >= 25 ms RF-idle window when connected); nrf52840 a 4 KB page is 85 one-ms partial-erase pulses plus ~1024/16 sixteen-word program steps for a full frame, each step stalling the core for at most ~1 ms (so the clock loses almost nothing; on the dk each step additionally waits for its own 2 ms MPSL timeslot, about 0.25 s idle and an unmeasured 0.4-0.8 s while connected, and the timeslot callback runs at RTC0 priority 0, which defers SysTick (the lowest priority) and USB by up to that step, never masks interrupts). Nothing depends on that clock beyond pacing (`ScanPacer` resyncs), BTstack timers and TinyUSB timeouts, which tolerate late ticks; the configurator's 1000 ms response timeout is the tight one (design risk R1). Revisit if a longer critical section is added; the clock is also what BTstack's timeouts use. Not redesigned for samd21.

`--check-polls` pins `smk_scan_idle` (the spin; on ESP32-C6 the call to `xTaskDelayUntil`) and `smk_now_us` on the SysTick ports, and `IdleProbe.anyKeyPressed` calling `smkSettleDelay` (checked on the `esp32c6_idle` overlay build).

**Debounce** (`Debounce.swift`): `DebouncedMatrix(totalKeys:policy:)` takes a `DebouncePolicy`. `.symmetric(samples: 5)` is the default and bit-identical to the old behaviour (5 agreeing samples either way). `.eager` (used only when the scan period is 1 ms: all ARM ports, and ESP32-C6 with `SMK_FAST_SCAN`) reports a press on the **2nd** agreeing sample (not the 1st, so a single-sample ghost is still rejected; lower `pressSamples` to 1 only after hardware check H4 shows no spurious keys), needs 5 for a release, and ignores a key's raw input for 5 samples after any stable transition (absorbs contact bounce; a press during the lockout is deferred, not lost).

**Debounce fallback** (ARM ports): `cmake -DSMK_EAGER_DEBOUNCE=OFF` (default ON = the eager policy above) defines `SMK_SYMMETRIC_DEBOUNCE` and uses `.symmetric()` (5 agreeing samples both ways) at the same 1 ms scan, so a press registers after 5 ms. **Hardware check:** on the first real ARM matrix, hold and tap keys looking for ghost or double presses (a typing test, or the latency trace's press counts); if any appear, rebuild with `-DSMK_EAGER_DEBOUNCE=OFF` and compare. No ARM board has a wired matrix verified yet.

**Latency trace** (`SMK_LATENCY_TRACE`, default off, compiled out entirely: `Kconfig` `SMK_LATENCY_TRACE` on ESP32-C6, `cmake -DSMK_LATENCY_TRACE=ON` on the ARM ports): `LatencyTrace` (SMKCore, pure) records scan-period min/avg/max, late scans, and press latency A (scan start to `router.send` returned) and B (first raw contact to the same point), flushed through `kb_log` while no key is down. The press edge arms only while a raw press is pending (raw down, debounced still up) and disarms when raw returns to the debounced state without a send, so rejected glitches and releases do not skew B (`LatencyTrace.observeScan`/`scanFinished`). `kb_log` is a real sink on ESP32-C6, the RP2040 family and SAMD21 (UART) only; on nRF52840/STM32F4/STM32WB read the global `smkLatencyStats` with a debugger.

**A board may declare a 0x0 matrix** (`feather_nrf52840` does, on purpose — nothing is wired to it). `app_main_swift` handles that with a `hasMatrix` flag rather than bailing out: scanning and the boot-time factory-reset key check are skipped, but transports still initialise and the main loop still turns. Do not restore an early `return` there — `smk_platform_poll()` is what pumps TinyUSB on the ARM ports, so a firmware that never reaches its loop can never service USB.

**Layer resolution** (`LayerEngine.getAction`): iterates layers from highest index to 0, skipping inactive layers and transparent keys, returning the first non-transparent action. Layer 0 is always active.

**HID dispatch**: On each tick, a `HIDReport` is built from all currently pressed key/modifier actions, then handed to a `TransportRouter` (`Sources/SMKCore/HIDTransport.swift`), which sends it to the BLE or wired `any HIDTransport` based on `ConnectionMode`. `app_main_swift` builds the router once at boot from the target's `makeBleTransport()` / `makeWiredTransport()` (init order: BLE, battery monitor, wired); `hasWiredBridge` is simply `wired != nil`. The scan loop no longer calls `send_keyboard_report`/`send_wired_report` directly — those remain only as the functions the conformers wrap.

### Shared Port Sources (`ports/common/`) — every ARM port

Files identical across ports live once here instead of as per-port copies:

| File | Responsibility | Compiled into |
|---|---|---|
| `BtstackFlashBank.swift` + `smk_btstack_tlv.c` | LE bond persistence: a Swift `hal_flash_bank_t` vtable over `FlashBankPair<PlatformFlashBackend>` and the C TLV context/none fallback (see the flash-store section) | stm32wb, nrf52840dk (NOT feather_nrf52840: no BLE linked) |
| `BleHidGatt.swift` | **the shared BTstack HID-over-GATT logic**: GATT/SM/advertising setup (`smk_ble_hid_gatt_setup()`, ends with `hci_power_control(HCI_POWER_ON)`), the HID event packet handler, and `send_keyboard_report()`. Each BTstack port keeps only its transport bring-up and calls `smk_ble_hid_gatt_setup()` after `hci_init()` — this file replaced four near-verbatim copies (the GATT halves of the two former RP2040 transports, and the C tails of the former `ble_hid_sdc.c` transport (now `ports/nrf52840/BleHidSdc.swift`)/`ble_hid_wb.c`) | pico_w, pico2_w, smk_kbd_rp2040, ortho60_rp2040, nrf52840, stm32wb (NOT plain pico/pico2 — its `@c` entry points reference BTstack symbols unconditionally, so it's only listed for boards that link BTstack) |
| `smk_hid_gatt_data.c` | `#include`s the build-generated `smk_hid.h` and exposes the GATT database via `smk_profile_data()` — an accessor function rather than a direct symbol binding because the standalone BTstack checkout's `compile_gatt.py` declares `profile_data[]` `static` (no external symbol) while pico-sdk's bundled version doesn't | same builds as `BleHidGatt.swift` |
| `usb_descriptors.c` | TinyUSB device + HID keyboard report descriptors (formerly four byte-identical per-port copies); the keyboard endpoint `bInterval` is 1 ms, the raw HID (keymap upload) endpoint 5 ms | all rp2040-family boards, nrf52840, stm32f4, stm32wb |
| `ScanIdle.swift` | `smk_scan_idle()`: `smk_platform_poll()` then spin to the next scan deadline (`ScanPacer` over `smk_now_us()`). Replaced the per-port `vTaskDelay` busy loops | all ARM ports (rp2040 family, nrf52840, samd21, stm32f4, stm32wb) |
| `SysTickClock.swift` | SysTick 1 ms clock: `smk_systick_start()`, `SysTick_Handler`, `smk_now_ms()`, `smk_now_us()` (swift-mmio-backed so the retry loop is volatile; DWT CYCCNT stall compensation on the Cortex-M4 ports). The RP2040 family defines its own `smk_now_us` from `time_us_64()` in `PlatformConfig.swift` | nrf52840, samd21, stm32f4, stm32wb (NOT rp2040) |
| `embedded_swift_glue.c` | `posix_memalign` + the Embedded-Swift Unicode linker stubs (formerly duplicated at the bottom of each ARM port's `platform_glue.c`; ESP32-C6 keeps its own stubs in `kb_main.c`) | all rp2040-family boards, nrf52840, stm32f4, stm32wb |

### RP2040 Platform Sources (`ports/rp2040/`)

| File | Responsibility |
|---|---|
| `GPIORegisters.swift` | RP2040 SIO registers (`0xD0000000`) — same API as ESP32 version |
| `BridgingHeader.h` | RP2040 bridging header: libc + platform glue prototypes (mostly comment blocks now — see file; the real glue is same-module Swift) |
| `CMakeLists.txt` | pico-sdk + native CMake Swift integration; auto-discovers swiftc |
| `GPIOInit.swift` | `init_keyboard_pins()` — Swift port of the former `platform/gpio_init.c`; rows driven / columns sensed by default (`colsAreDriven: false`) |
| `UsbHid.swift` | `init_wired_link()` / `send_wired_report()` via TinyUSB — Swift port of the former `platform/usb_hid.c`; also `UsbHidTransport` and `makeWiredTransport()`; on the RM2 boards also `smkUsbMounted()`/`smkUsbSuspended()` for `AutoConnection` |
| `PlatformConfig.swift` | board/connection-mode config and `kb_log` — Swift port of the portable half of the former `platform/platform_glue.c` (`main()`, `posix_memalign`, and the Unicode-stdlib linker stubs stay in C — see that file) |
| `FlashBackend.swift` | `RP2040FlashBackend`, the `FlashBackend` behind the shared `FlashKeymapStore` (Sources/SMKCore/FlashKeymapStore.swift) for every RP2040/RP2350 board: one 4 KB sector (erase unit 4096, program unit 256), read through the XIP window, erased/programmed by pico-sdk's `flash_range_erase`/`flash_range_program` (which end in `rom_flash_flush_cache()`, so the store's read-back verify sees real flash) inside the interrupts-off `~Copyable` `FlashWriteCriticalSection`. Sector offset from `smk_keymap_store_offset()` (last sector, or the one before on RP2350, see the bonds paragraph). The frame format is the old store's, unchanged: frames the pre-F3 RP2040 store wrote still load. Replaced `KeymapStoreFlash.swift` |
| `LedStripDriverPIO.swift` | SK6812MINI-E per-key RGB chain driver (PIO-based), both RM2 boards (`smk_kbd_rp2040`, `ortho60_rp2040`) — Swift port of the former `platform/led_strip_driver.c`; caps each channel at 25 % (64 of 255, pending the LED-current hardware check); on ortho60_rp2040 the LED rail (VLED, GPIO18) starts off, is switched on (plus 1000 us) before the first frame with a lit pixel and off again right after an all-dark frame (no hold-off: flush runs only when a pixel changes); PIO state-machine claiming/program-loading stays in `platform/ws2812_pio_shim.c` |
| `BleHidPicoW.swift` | BLE transport bring-up for all four CYW43 boards (pico_w, pico2_w, smk_kbd_rp2040, ortho60_rp2040: `cyw43_arch_init()` + the shared GATT setup call); plain Pico/Pico 2 get just `makeBleTransport()` returning nil in its `#else` branch (no no-op `init_ble_hid`/`send_keyboard_report` stubs any more) — the HID-over-GATT logic itself is `ports/common/BleHidGatt.swift` |
| `platform/tusb_config.h` | TinyUSB device config (descriptors themselves are `ports/common/usb_descriptors.c`) |
| `platform/platform_glue.c` | `main()` — the non-portable remainder of the former full file, see `PlatformConfig.swift` above (`posix_memalign`/stdlib stubs now in `ports/common/embedded_swift_glue.c`) |
| `platform/btstack_config.h` | BTstack config (CYW43 boards only) |
| `platform/smk_hid.gatt` | GATT database for BLE HID (compiled to `smk_hid.h` at build time) |
| `platform/gpio_init_wrappers.c` | non-inline wrapper entry points for pico-sdk's `static inline` `hardware/gpio.h` functions, so `GPIOInit.swift` can bind them via `@_extern(c, ...)` |
| `platform/flash_irq_wrappers.c` | non-inline wrappers for pico-sdk's `static inline`/`__force_inline` `hardware/sync.h` interrupt-disable functions, plus the keymap sector offset (`smk_keymap_store_offset()`, rule in `platform/smk_flash_layout.h`) — all needed by `FlashBackend.swift` |
| `platform/ws2812_pio_shim.c` | narrow C remainder for the RGB driver: instantiates the build-generated `ws2812_program` PIO program struct and claims/loads the PIO state machine, since hand-replicating that generated struct layout in Swift would be fragile for no benefit — see `LedStripDriverPIO.swift` |
| `platform/smk_bond_tlv.c` | BLE bond persistence layout check for the CYW43 boards: only the `_Static_assert`s that pico-sdk's `pico_btstack_flash_bank` sits directly below the keymap sector (flash size − 12 KB / − 8 KB, or − 16 KB / − 12 KB on pico2_w, see the RP2040-bonds paragraph) |

### nRF52840 board (nrf52840dk / PCA10056) — read before flashing real hardware

**The GPIO pin map for this board (`boards/nrf52840dk.json`'s `matrix`) is a placeholder, not a verified pin assignment.** No board schematic was consulted when choosing it — see that file's own `comment` ("GPIO map deferred to hardware bring-up... Placeholder pin numbers here MUST be replaced before this board is ever flashed"). It MUST be replaced with real, schematic-verified pin assignments before this board is ever flashed to physical hardware — using the placeholder numbers as-is risks driving pins that aren't wired the way the firmware assumes.

Other known gaps on this port, briefly (this is a build-only pass — see `docs/superpowers/specs/2026-08-09-nrf52840-support-design.md`):
- **The `.bss`-zeroing bug that killed the `feather_nrf52840` board applied here too**, and is now fixed for both (`__STARTUP_CLEAR_BSS` in `ports/nrf52840/CMakeLists.txt` — see the Feather section below for why a missing `.bss` clear hangs any Swift build on its first lazy global). Nothing on this board has been run on hardware, so treat the rest of its boot path as unproven in the same way.
- **Runtime keymap store is real now, hardware-unverified** (`ports/nrf52840/FlashBackend.swift`, `0xFF000` on the dk; see the flash-store section) — build-only until hardware checks H1-H3 pass.
- **LE bonds persist across reboots now, hardware-unverified** (two 4 KB banks at `0xFD000`/`0xFE000` via `ports/common/BtstackFlashBank.swift`; hardware checks H3, H4).
- **No real clock**: `hal_time_ms()` (`ports/nrf52840/platform/ble_hid_sdc.c` — now a slim C remainder; the SDC transport itself is `ports/nrf52840/BleHidSdc.swift`, including a verified Swift `hci_transport_t` mirror), `tusb_time_millis_api()` (`ports/nrf52840/UsbHid.swift`), and the `vTaskDelay` busy-loop (`ports/nrf52840/platform/platform_glue.c`) used to be uncalibrated per-call/per-loop counters. **Resolved by `ports/common/SysTickClock.swift`**: `hal_time_ms()` and `tusb_time_millis_api()` now return the SysTick millisecond clock (so BTstack's HCI-init timeouts run in real time for the first time on this port: re-test BLE bring-up, hardware check H9), and `vTaskDelay` is gone (`smk_platform_poll` + the shared pacer replaced it).

### nRF52840 Feather board (`SMK_TARGET_BOARD=feather_nrf52840`) — USB HID verified on hardware 2026-09-02

A separate board variant of the same nRF52840 target above (`./build_nrf52840.sh feather`). It
exists as a USB-enumeration bring-up target only: no matrix is wired, and
`boards/feather_nrf52840.json` declares an empty `rows`/`cols` matrix specifically so no GPIO pin
is ever touched. BLE init (`init_ble_hid()`) and MPSL init (`mpsl_glue_init()`) are both skipped
for this board, keeping its scope to USB HID.

**The board name is wrong, and deliberately kept.** The physical board is a **Seeed XIAO nRF52840
Sense** — confirmed by reading its `INFO_UF2.TXT` (Board-ID `Seeed_XIAO_nRF52840_Sense`, UF2
Bootloader 0.6.1, **SoftDevice S140 version 7.3.0**). It is neither an Adafruit Feather nor the
nice!nano an earlier session inferred from a bootloader USB product string. The name stays because
the flash layout and bootloader conventions match regardless, and renaming the board would churn
the linker script, the CMake board id, `boards/*.json`, and the generated default keymap for no
functional gain. **S140 v7.3.0 confirms `FLASH ORIGIN = 0x27000` in
`ports/nrf52840/linker/feather_nrf52840.ld` is exactly right** — that was previously an unverified
assumption.

**A second, independent reason this board could not enumerate USB (design R7): fixed, and also found and fixed on hardware.** `Sources/smk/Main.swift`'s `app_main_swift` used to reject an empty matrix by logging `Critical Error` and returning *before* `init_wired_link()`, so TinyUSB was never initialised on this board (whose config declares 0x0 on purpose, so no GPIO is touched). Now a board with both rows and cols empty is a valid zero-key board: it logs one line, passes empty pin lists to `KeyMatrix` (no pin init), and runs everything else in the normal order (transports, keymap store load, the USB keymap upload channel, `smk_scan_idle()` pacing), while the scan, debounce and event stages iterate over zero keys (pinned by `zeroKeyBoardScanLoopStagesAreNoOps`), the factory-reset hold loop is skipped, and RGB is skipped. Exactly one of rows/cols empty is still logged as an invalid config, but is treated the same way (empty pin lists) so a misconfigured board stays reachable over USB. main's independent hardware bring-up fix (a `hasMatrix` flag, commit e339be5) found the same bug on the real board; this branch keeps its own, more complete version of it (pacer-based reset hold, `zeroKeyBoardScanLoopStagesAreNoOps`). The old early return was orthogonal to the `SCB->VTOR` fix below; all of them had to be right for the board to enumerate, and the combination is hardware-verified.

Its onboard LEDs are P0.26 red, P0.30 green, P0.06 blue, all **active LOW**.

#### The four bugs this bring-up found — read these before touching the port

All four had to be right before a single byte reached the host. Three of them were invisible to
every build-only pass, and the first affects **both** nRF52840 boards.

1. **`.bss` was never zeroed** (`ports/nrf52840/CMakeLists.txt`) — the one that actually killed it,
   and it would have broken *any* Swift code on this port, not just USB. The build defines
   `-D__START=main` to skip newlib's `crt0`, but `crt0` is also what zeroes `.bss`, and
   `gcc_startup_nrf52840.S`'s own bss-clearing block only compiles in under `__STARTUP_CLEAR_BSS`,
   which nothing defined. Every Swift lazy global's `swift_once` token therefore came up holding
   whatever was in RAM at reset; a nonzero token sends `swift_once` down its "another thread is
   already initializing this" path, which **spins forever** on a single-core no-RTOS target. The
   board hung dead on its very first access to a Swift global. Fixed by defining
   `__STARTUP_CLEAR_BSS`; verify with `arm-none-eabi-objdump -d` that `Reset_Handler` has a second
   store loop (zeroing `__bss_start__`..`__bss_end__`) after the `.data` copy and before
   `SystemInit`. **This bug is live for `nrf52840dk` too** — that board has simply never been run
   on hardware.
2. **USB power-event init was coupled to MPSL** (`ports/nrf52840/MpslGlue.swift`) — TinyUSB's
   `dcd_nrf5x.c` sets `NRF_USBD->ENABLE`, starts HFCLK and asserts the D+ pull-up **exclusively**
   from inside `tusb_hal_nrf_power_event()`; nothing else in TinyUSB ever calls it. That call
   used to live in `smk_usb_power_init()`, which was reachable only from `mpsl_glue_init()` — and
   `main()` skips MPSL entirely on this board. So the board could never present a USB device at
   all, no matter what else was correct. `smk_usb_power_init()` is now `@c`-exported and
   called from `main()` on every board, and arms the POWER_CLOCK NVIC line itself (MPSL used to do
   that as a side effect). Do not re-couple it to the radio stack: having a USB peripheral is not
   the same fact as running a radio.
3. **`app_main_swift` returned before `init_wired_link()` on a zero-key board**
   (`Sources/smk/Main.swift`) — the empty-matrix check used to log `Critical Error` and `return`,
   on the one board whose entire purpose is USB enumeration. It is now a `hasMatrix` flag: an
   empty matrix logs, skips the factory-reset key check and leaves the scan a no-op, but
   transports still initialise and the main loop still turns. That matters beyond this board —
   `smk_platform_poll()` (called by `smk_scan_idle()`; it was `vTaskDelay()` on main) is what pumps TinyUSB on the ARM ports, so a firmware that never reaches its
   loop can never service USB.
4. **`smk_platform_poll()` (then `vTaskDelay()`) and `POWER_CLOCK_IRQHandler` pumped uninitialised subsystems** — both drove
   MPSL, the SoftDevice Controller and BTstack's run loop unconditionally, on a board where none
   of the three are ever initialised. This only became reachable once fix #3 let the loop run.
   Both are now `#if !SMK_BOARD_FEATHER_NRF52840`-gated.

The earlier-found **`SCB->VTOR` relocation** (`smk_relocate_vector_table()`, first thing in
`main()`) is confirmed working: it is what lets the board reach `main()` at all when linked at
`0x27000` under the factory bootloader. CLAUDE.md previously attributed this board's silence to
that fix alone — it was necessary, but on its own it was one of five required conditions.

#### Boot-stage LED probe — the only debug channel this board has

`kb_log` is a no-op here and no RTT or UART is wired, so `smk_boot_stage(n)` in
`ports/nrf52840/platform/platform_glue.c` displays `n` as a 3-bit binary code across the three
onboard LEDs (bit 0 red, bit 1 green, bit 2 blue) and is called from Swift via `@_extern(c)`.
It is compiled in only for this board. Stages currently in place: 1 `main()` entered, 2 entered
`smk_usb_power_init`, 3 POWER `INTENSET` written, 4 POWER_CLOCK NVIC enabled, 5 `USBREGSTATUS`
read, 6 USB DETECTED handled, 7 USB READY handled; the scan loop then alternates 7 and 1 (about every 250 ms, a divider in `smk_platform_poll`), so a
**blinking** board is running and a **steady** code is a board stopped at exactly that line. This
is what localised bug #1 — "green only" (code 2) said the hang was between two adjacent
statements, which no amount of reasoning about USB would have found. Keep it, or something like
it, until this port has a real logging channel.

#### Flashing this board

Both paths work on this board; DFU-over-serial is the one to reach for.

**`adafruit-nrfutil` DFU-over-serial — reliable, used for every flash in the 2026-09-02 session:**
```bash
pip3 install adafruit-nrfutil   # in a venv if your Python is externally-managed (PEP 668)
adafruit-nrfutil dfu genpkg --dev-type 0x0052 \
    --application build_nrf52840_feather_nrf52840/smk_nrf52840.hex \
    smk_nrf52840_dfu.zip
# Enter the bootloader first — see below — then, while it's still active:
adafruit-nrfutil dfu serial -pkg smk_nrf52840_dfu.zip -p /dev/cu.usbmodemXXXX -b 115200
```
It prints `Device programmed.` on success — trust that over guessing from LED behaviour.

**Drag-and-drop UF2 — works, but flaky on current macOS.** The `XIAO-SENSE` volume does mount
(contradicting an earlier session's note, which was written against a different physical board),
but `cp` onto it failed with `Permission denied` on one attempt and succeeded on another under
macOS's FSKit `msdos` driver. A *successful* copy always ends with
`could not copy extended attributes ... Device not configured` — that is not an error: the
bootloader reboots the instant it receives the last block, so the volume vanishes before `cp` can
set xattrs.

- **Entering the bootloader**: double-tap RESET (the small button beside the USB-C connector), two
  quick taps ~0.3–0.5 s apart. The bootloader enumerates as **PID 0x0045** (the application is
  0x8045), which is the reliable way to confirm entry — `ioreg -p IOUSB -w0 -l | grep idProduct`.
  If the board is currently enumerating over USB, `stty -f /dev/cu.usbmodemXXXX 1200` (the
  1200-baud touch Arduino/`bossac` use) triggers it programmatically and is more reliable than the
  button. It cannot help when the running firmware enumerates nothing — then the button is the
  only way in, which is exactly the situation during a failed bring-up.
- This board has no SWD/J-Link recovery path in this project's tooling — the linker script
  deliberately coexists with the factory bootloader/SoftDevice rather than overwriting them, so
  DFU-over-serial (or UF2) stays the recovery path rather than needing external debug hardware.

### STM32WB Platform Sources (`ports/stm32wb/`)

| File | Responsibility |
|---|---|
| `GPIORegisters.swift` | GPIOB register access — same `outSet`/`outClear`/`input` API as the other ports |
| `ClockInit.swift` | HSE/HSI48/CRS clock bring-up (Swift port of the equivalent STM32F4 init, adapted for the WB55's clock tree), plus `smk_enable_lse_and_rf_wakeup_clock()` — the LSE + RF-wakeup-clock bring-up CPU2's link layer needs, called from `ble_hid_wb.c`'s `init_ble_hid()` (ported from that file's former C implementation). All register access is swift-mmio (`rcc`/`pwr` blocks declared here, shared by `HwIpcc.swift`/`GPIOInit.swift`/`UsbHid.swift`); post-clock-enable read-backs are explicit `.read()` calls, which swift-mmio issues as real, ordered volatile loads |
| `GPIOInit.swift` | `init_keyboard_pins()` — matrix pin configuration on GPIOB |
| `UsbHid.swift` | `init_wired_link()` / `send_wired_report()` via TinyUSB's `fsdev` driver; `UsbHidTransport` and `makeWiredTransport()` |
| `HwIpcc.swift` | IPCC (Inter-Processor Communication Controller) **hardware layer only** — the `HW_IPCC_*` entry points ST's vendored `tl_mbox.c` calls down into: enabling the IPCC peripheral clock, releasing CPU2 from reset (PWR_CR4's C2BOOT), per-channel TX/RX mask manipulation, both IPCC NVIC IRQ handlers dispatching to the transport layer's channel callbacks, and `smk_ipcc_reset()` (pre-`TL_Init()` channel-flag/mask reset, ported from `ble_hid_wb.c`'s former C). It knows nothing about BTstack, HCI, or the CPU2 boot/SHCI handshake — those live in `platform/ble_hid_wb.c` |
| `FlashBackend.swift` | the flash backend behind the shared `FlashKeymapStore` and the BLE bond banks, including the CPU1/CPU2 flash-sharing protocol, the SFSA guard, and the strong ECC `NMI_Handler` — see "Flash-backed keymap store" below (replaced `KeymapStoreStub.swift`) |
| `BridgingHeader.h` | STM32WB bridging header |
| `CMakeLists.txt` | hand-rolled CMake + Ninja build, no vendor SDK CMake integration — auto-discovers swiftc |
| `linker/` | hand-written GCC linker script (cmsis-device-wb ships no linker script, same gap as cmsis-device-f4) |
| `platform/tl_mbox.c`, `platform/shci.c`, `platform/shci_tl.c`, `platform/shci_tl_if.c`, `platform/stm_list.c`, and related headers | **vendored byte-for-byte** (not edited — see below) from STM32CubeWB v1.24.0's IPCC transport layer: ST's mailbox protocol for talking to CPU2's HCI-Layer firmware. See the license note immediately below before distributing anything built from this port. |
| `platform/hci_tl.c`, `platform/hci_tl_if.c` | vendored on disk but **deliberately NOT compiled** — see the "`hci_tl.c` is excluded on purpose" note below before adding them to the build |
| `platform/ble_hid_wb.c` | **the BLE transport implementation for this port**: the CPU2 boot sequence (`TL_Init`/`TL_MM_Init`/`TL_Enable`/`shci_init`/`SHCI_C2_BLE_Init` — LSE/RF-wakeup-clock and IPCC reset are now Swift, see `ClockInit.swift`/`HwIpcc.swift` above), the `hci_transport_t` bridge that carries BTstack's HCI traffic over the vendored mailbox layer (including the BTstack run-loop data source and the main-context event delivery queue), and the SysTick 1ms time base and `hal_*` hooks BTstack needs. The HID-over-GATT setup, advertising/security-manager configuration, and `send_keyboard_report()` are the shared `ports/common/BleHidGatt.swift`; `init_ble_hid()` here ends by calling its `smk_ble_hid_gatt_setup()` |
| `platform/tusb_config.h` | TinyUSB device config (descriptors themselves are `ports/common/usb_descriptors.c`) |
| `platform/smk_hid.gatt` | GATT database for BLE HID (compiled to a header at build time) |
| `platform/platform_glue.c`, `platform/cortex_m_intrinsics.c` | `main()`/`_init` and the CMSIS core-intrinsic wrappers Swift cannot express (PRIMASK save/restore, SEV/WFE — `asm volatile` static inlines with no symbol to bind) (stdlib stubs/`posix_memalign` now in `ports/common/embedded_swift_glue.c`) |

**Vendored files are byte-identical to upstream — adapt via stand-in headers, not by editing them.** Every `.c`/`.h` taken from STM32CubeWB was copied verbatim, ST copyright headers intact, with not one line modified. The adaptations this project needed (replacements for CubeMX-generated headers the vendored sources `#include`) live instead in four small project-local stand-ins: `platform/tl_dbg_conf.h`, `platform/utilities_common.h`, `platform/ble_common.h`, `platform/ble_const.h`. Keep it that way — re-syncing against a newer CubeWB should be a straight file copy. (Include-path ordering matters here: BTstack's checkout vendors its own ST HAL tree containing real headers with those same four filenames, so `ports/stm32wb/CMakeLists.txt` deliberately adds only `${BTSTACK_PATH}/src`, `/platform/embedded` and `/3rd-party/*` — never anything under BTstack's `port/` subtree.)

**`hci_tl.c` is excluded from the build on purpose — do not "helpfully" re-add it.** It is vendored on disk (`platform/hci_tl.c`, `platform/hci_tl_if.c`) as part of the CubeWB vendoring record, but is not in `CMakeLists.txt`'s `stm32wb_ipcc_srcs`, for two independent hard reasons:
1. `hci_tl.c` defines `void hci_init(void (*)(void *), void *)`, which collides at link time with BTstack's `src/hci.c` `void hci_init(const hci_transport_t *, const void *)` — both are unconditionally in the link, so building it is a duplicate-symbol error.
2. `hci_tl.c` routes HCI Command Complete/Status events into a private queue drained only by ST's own blocking `hci_send_req()` API, which BTstack never calls. BTstack **is** the HCI host in this port and needs to see every event.

BTstack's own reference port for this exact chip makes the same call (`~/btstack/port/stm32-wb55xx-nucleo-freertos/Makefile` builds `shci_tl.c`, `shci_tl_if.c`, `tl_mbox.c`, `shci.c`, `stm_list.c` — and no `hci_tl.c`). Consequence: of the transport layer's two application-level callbacks, only `shci_notify_asynch_evt()` still has a caller, and it is implemented in `platform/ble_hid_wb.c`. `platform/ble_common.h`/`ble_const.h` existed solely to satisfy `hci_tl.c`'s `#include`s and are now unused.

### STM32WB board (NUCLEO-WB55RG) — read before flashing real hardware, and before distributing a build

**License conflict — unresolved by deliberate decision.** This repository is licensed GPL-3.0 (see root `LICENSE`), with an additional permission under section 7, see `LICENSE-EXCEPTION.md`. The IPCC transport-layer files vendored into `ports/stm32wb/platform/` from STM32CubeWB (`tl_mbox.c`, `shci.c`, `shci_tl.c`, and related headers) are distributed by ST under the SLA0044 license, whose clause 5 explicitly forbids redistributing SLA0044-licensed software under GPL terms. This is a real, currently-unresolved conflict between this repo's license and its vendored dependencies — it was flagged during this port's implementation, and the decision (made explicitly, not by omission) was to continue the port and defer resolution rather than pause or restructure now. **Do not release or otherwise distribute a build of this port** until the maintainer has reviewed and resolved this — via a carve-out, re-licensing, replacing the vendored files, or another approach not yet decided.

Other known gaps on this port, briefly (build-only pass):
- **The GPIO pin map is an explicit bring-up placeholder, not a real keyboard layout** — `boards/stm32wb_nucleo.json` is a 5×5 test matrix on GPIOB pins 0–9, same placeholder-until-schematic-verified pattern as the nRF52840 and STM32F4 ports.
- ~~HSE capacitor tuning from factory OTP is not applied.~~ **Fixed.** `ClockInit.swift`'s `smk_clock_init()` now reads the per-die HSE trim from the WB55's OTP area (record id 0, byte offset 6 — same layout ST's own `Config_HSE()`/`LL_RCC_HSE_SetCapacitorTuning()` reads, independently re-derived from public register/memory-map facts rather than copied from ST's SLA0044-licensed `otp.c`) and applies it to `RCC.HSECR` right after HSE stabilizes. Still unverified against a real board's actual RF frequency accuracy — the register-level logic is confirmed against `stm32wb55xx.h`, but nothing here can confirm the *result* without a real crystal and a frequency counter.
- **CPU2 firmware is a separate, manual flashing step this project does not automate.** The WB55's on-chip Cortex-M0+ radio coprocessor (CPU2) must be flashed with ST's **"HCI Layer"** wireless-coprocessor firmware specifically — e.g. `stm32wb5x_BLE_HCILayer_extended_fw.bin` from `STM32CubeWB/Projects/STM32WB_Copro_Wireless_Binaries/STM32WB5x/` in the vendored `STM32CubeWB` checkout. The "Full Stack" firmware variant will **not** work with this port's BTstack-based host (this port supplies its own BLE host stack over IPCC/HCI, whereas "Full Stack" runs the host on CPU2 itself). Flash CPU2 with ST's own tooling (e.g. STM32CubeProgrammer) before expecting BLE HID to come up — this repo's build only produces the CPU1 (application) image.

### Flash-backed keymap store (samd21, stm32f4, stm32wb, nrf52840)

Design: `docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md` (Tasks A, B and C). The ports keep the protocol, the 11-byte frame (`KeymapFrame.swift`, 4096 bytes) and the RP2040-style flow: staged in RAM, CRC-checked on COMMIT, then erased and programmed, then read back through the memory map. The logic is the shared `FlashKeymapStore`; each port supplies only a `FlashBackend` in `ports/<port>/FlashBackend.swift` (it replaced `KeymapStoreStub.swift`) and `let platformKeymapStorage: any KeymapStorage = FlashKeymapStore(backend: ...)`. A failed or interrupted COMMIT leaves the old keymap, or "nothing stored" (the compiled default); the magic unit is programmed last, so a half frame never validates.

| Port | Region | Erase / program unit | Notes |
|---|---|---|---|
| samd21 | `0x3F000-0x3FFFF` (last 16 rows; linker `rom` shortened by 4 KB, region `keymap_store`) | row 256 B / page 64 B | NVMCTRL with `CTRLB.MANW` = 1: erase = ADDR (byte address / 2) + `CTRLA` ER, program = PBC, 16 x 32-bit page-buffer stores, ADDR, WP; region unlocked via UR if LOCK says locked; INVALL after each run. Poll: `smk_samd21_nvm_wait_ready`. Build-only (USB enumeration is still broken on this board) |
| stm32f4 | sector 1, `0x08004000` (16 KB erase unit; the frame uses the first 4 KB) | sector 16 KB / word 4 B | Linker: `FLASH_VECTORS` (sector 0, only `.isr_vector`) / `KEYMAP_STORE` (sector 1) / `FLASH` from `0x08008000` for code. Erase = unlock, `CR` = PSIZE x32 + SER + SNB, STRT, wait BSY; program = PG + volatile word stores; the data cache is flushed (DCEN off, DCRST pulse, DCEN on) after both, because a stale cached 0xFF line would make the verify read lie. Poll: `smk_stm32f4_flash_wait_idle`. The `.bin` is gap-filled with `0xFF` (`objcopy --gap-fill`), but it still spans sector 1, so a DFU `.bin` reflash clears the stored keymap (design R6) |

| stm32wb | page 111, `0x0806F000` (4 KB erase unit, 8-byte double-word program); bond banks pages 109/110 (`0x0806D000`/`0x0806E000`) share the 12 KB `STORAGE` linker region; `FLASH` shrank from 448 KB to 436 KB, with an ASSERT keeping the image out of it | page 4 KB / double word 8 B | Shares flash with CPU2 (see below). Polls: `smk_stm32wb_flash_wait_idle`, `smk_stm32wb_flash_wait_not_suspended`, `smk_stm32wb_hsem_lock` |

| nrf52840dk | keymap `0xFF000`, bond banks `0xFD000`/`0xFE000` (4 KB each), bond erase journal page `0xFC000` (`__smk_bond_journal_start/end`; the image ASSERT keeps code below it), reserved by `linker/storage_nrf52840dk.ld` (an extra `-T` carrying the symbols and an ASSERT; the SDK's `MEMORY` is not edited) | page 4 KB / word 4 B | Flash ops run inside MPSL timeslots (`FlashSync.swift`, see below) whenever `mpsl_is_initialized()`, else directly; `main()` starts MPSL before the store is ever used, so on the dk it is always the timeslot path. `smk_bond_storage_init()` (scrub, then BTstack's TLV init, then the boot-time spare-bank erase) runs in `initBleHidSdc` before `hci_init`. Default BTstack delete layout (rewrite the tag word with 0, the second of the two writes a word allows), `NVM_NUM_DEVICE_DB_ENTRIES` 16. `.got` moved to flash in `data_rel_ro_flash.ld` |
| feather_nrf52840 | keymap `0xF3000`, top page of the bootloader's DFU-preserved app-data area; the app now ends at `0xEA000` (`FLASH LENGTH 0xC3000`, was `0xCD000`), with ASSERTs in `feather_nrf52840.ld` | page 4 KB / word 4 B | Direct NVMC steps from the main loop, no `mpsl_timeslot_*` symbol linked (gate-checked; since the main-branch bring-up fixes gated the MPSL/SDC/BTstack pumps and the MPSL clock IRQ forward off on this board, no MPSL, SDC or BTstack run-loop code is linked at all, flash 40212 -> 37720). No bonds (no BLE). The empty-matrix early return in `Main.swift` that blocked it is fixed (design R7, hardware-verified to the extent that the board enumerates), so the store is reachable over USB |

**nRF52840 flash ops** (`ports/nrf52840/FlashBackend.swift`, `FlashSync.swift`): erase is partial-erase pulses (`CONFIG.WEN` = Een, `ERASEPAGEPARTIALCFG` = 1 ms, `ERASEPAGEPARTIAL` = page, wait `READY`), 85 per page (nrfx's 52840 rule); program is `CONFIG.WEN` = Wen and up to 16 volatile word stores each preceded by a `READY` wait and followed by a DMB. `NvmcWorkPlan` (SMKCore, host-tested) slices a run; the step cursor is one integer. Timeslot path (dk): `mpsl_glue_init` hands MPSL a 96-byte session context (`mpsl_timeslot_session_count_set`) right after `mpsl_init`; one session is opened lazily and kept; each op's first request is EARLIEST/NO_GUARANTEE/NORMAL, 2 ms, 30 ms timeout; `SIGNAL_START` (RTC0, priority 0) runs one step and returns a NORMAL request 2 ms after its own start, then `ACTION_END` after the last; `BLOCKED`/`CANCELLED`/`SESSION_IDLE` arrive only through `mpsl_low_priority_process`, which the main-context wait `smk_nrf_flash_sync_wait` calls in a loop (it deliberately does not run `smk_platform_poll`, since the op may itself be inside BTstack's run loop) and re-requests EARLIEST at HIGH priority with the maximum timeout after a refused slot. A 10 s deadline, a refused session, or MPSL running without timeslot setup fails the op (returns false, the store keeps its old keymap or "nothing stored") and never falls back to stalling the radio. All callback/main shared state is one heap block read and written only through swift-mmio registers (volatile). Size: nrf52840dk and feather_nrf52840 grew past +2 % on purpose.

The sizes of these ports grew past +2 % on purpose (real feature); the gate's baseline is the `6.4.2-rm2` row (previously `6.4.2-bonds`) of `docs/superpowers/notes/swift64-sizes.md`. Hardware checks are the design's H1, H2 and H7 (Black Pill), H1, H2, H4, H6 (NUCLEO-WB55RG), H1-H4 (nrf52840dk: COMMIT while advertising and connected, response time under 1 s, read the page back; pair, reset, reconnect without re-pairing; about 60 pair/remove cycles to force a bank migration), and H1, H2, H5 (feather, now enumerating on hardware, so these can finally be run: COMMIT, reset, and app-DFU via `adafruit-nrfutil` must keep the keymap). Open risks for the nrf52840dk: the 1 ms partial erase and 2 ms back-to-back slot distance have not run on silicon (both are single constants, `smkNvmcPartialEraseStepMs` and `slotLengthUs`); whether `SIGNAL_START` can overstay a slot under load; grant latency while connected. SAMD21 is build-only.

**STM32WB flash sharing with CPU2** (`ports/stm32wb/FlashBackend.swift`, re-derived from register facts and ST's published protocol; no SLA0044 source copied or newly vendored). Per erase or program run: enable `RCC_AHB3ENR.HSEMEN` (nothing else in the port did), take hardware semaphore 2 (flash ownership, 1 s timeout), clear SR errors, unlock; an erase is bracketed by `SHCI_C2_FLASH_EraseActivity(ON/OFF)`. Per page or double word: wait at least 5 us (`smkSettleDelay`), wait `PESD` = 0 (2 s timeout), then PRIMASK off, in SEM7 mode take semaphore 7 (retry from the PESD wait if CPU2 holds it), run exactly one page erase or one double word, release SEM7, PRIMASK restored. After the first CPU2-READY op the backend asks CPU2 for `FLASH_ACTIVITY_CONTROL_SEM7`; on any other status it stays in PES mode, whose after-issue stall cannot be bounded (design R4). Before CPU2 is READY (`smk_wb_cpu2_ready()`, `ble_hid_wb.c`) only semaphore 2 is taken; the first-boot bond-bank erase inside `init_ble_hid` takes that path. A timeout before an op leaves that unit untouched, so a failed COMMIT keeps the old keymap. Those timeouts cover the hardware waits (semaphores, PESD); the SHCI calls (`SHCI_C2_SetFlashActivityControl`, `SHCI_C2_FLASH_EraseActivity`, and boot's `SHCI_C2_BLE_Init`) are bounded to 2 s each by this project's strong `shci_cmd_resp_wait`/`shci_cmd_resp_release` in `platform/ble_hid_wb.c` (ST's weak defaults spin forever and are overridden; build-only, hardware-unverified). The first timeout latches CPU2 as unresponsive (`smk_wb_cpu2_unresponsive`) and writes a failure command-complete (status `SHCI_FUS_CMD_NOT_SUPPORTED`, 0xFF) into the system command buffer so the caller sees failure; from then on `FlashBackend.swift` refuses every erase/program run (store keeps its old keymap) and **no further SHCI command is ever sent**, since a late CPU2 answer would be mistaken for the next command's. A `SHCI_C2_BLE_Init` timeout or rejection means BLE never comes up (BTstack stays in INITIALIZING; no `HCI_EVENT_TRANSPORT_READY`) while USB HID and the scan loop keep running. **While a BLE connection is active, CPU2 blocks flash until the RF has been idle for 25 ms or more, so a keymap COMMIT/ERASE then will probably time out** (it fails cleanly and keeps the old keymap): disconnect BLE before uploading a keymap. **SFSA guard**: at backend init, if `FLASH->SFR.FSD` = 0 and `SFSA << 12` is at or below the end of the storage region, the backend disables itself (store off; bonds fall back to `btstack_tlv_none`, whose `get_tag` always fails, so bonding does not work at all, not even within one session: deliberately no RAM backend, 8 KB for a path only a misconfigured SFSA reaches; the guard logs nothing, since `kb_log` is a no-op placeholder on this port); CPU2's HCILayer_extended installs at `0x080DC000`. **ECC NMI**: a torn double word (power loss mid-program) raises `ECCR.ECCD` and an NMI; the startup file's weak handler is an infinite loop, so `FlashBackend.swift` defines a strong `NMI_Handler` that records `0x08000000 + ADDR_ECC * 8` and clears the flag, but only when `SYSF_ECC` is clear and the address lies in the storage window `[0x0806D000, 0x08070000)`; any other NMI, including a double error in code or rodata, still spins. The x8 address scale is still unverified on hardware (check H6). `withContents` then erases the affected page if it lies in the region and reads again, so the store sees "no frame" and BTstack sees an empty bank (a deliberate simplification of the design's "treat as invalid and erase": the erase happens inside the backend, so the shared store and bank pair need no ECC knowledge). Flash caches are flushed after programs as well as erases (the design only required erases), because TLV reads between writes could otherwise hit a stale 0xFF line.

**BLE bond persistence** (stm32wb and nrf52840dk; both use the shared code, the rest is per port): `ports/common/BtstackFlashBank.swift` is a Swift `hal_flash_bank_t` vtable over `FlashBankPair<PlatformFlashBackend>`; a port provides `typealias PlatformFlashBackend` and `PlatformFlashBackend.bondRegion()` (built from `__smk_bond_store_start/end`). `ports/common/smk_btstack_tlv.c` is the only C: the config-dependent `btstack_tlv_flash_bank_t`, then `btstack_tlv_set_instance` and `le_device_db_tlv_configure`; if the backend is disabled it installs `btstack_tlv_none` instead (`le_device_db_tlv` dereferences its TLV unconditionally, so it must never be NULL). `smk_bond_storage_init()` runs in `init_ble_hid` before `hci_init`, hence before `sm_init`. CMake links `le_device_db_tlv.c` and `btstack_tlv_flash_bank.c` instead of `le_device_db_memory.c`; `btstack_config.h` defines `NVM_NUM_DEVICE_DB_ENTRIES 16`. `btstack_tlv_none.c` is still linked, deliberately, for the fallback.

**Idle spare-bank erase** (stm32wb and nrf52840dk): BTstack's migration skips its erase only when the target bank reads blank, so after each migration the old bank (now the dirty spare) is blanked from the main loop. `smk_bond_maintain()` (`ports/common/BtstackFlashBank.swift`) runs once per `smk_platform_poll()` (after `smk_ble_poll` on stm32wb, after the BTstack run-loop pump on the dk; not on feather). The decision is the pure `SpareBankMaintainer` (SMKCore): it acts only when BTstack's current bank (`smk_btstack_tlv_current_bank()`, -1 with the none-TLV) differs from the one whose spare was last cleaned, only while no BLE link exists, and after a failed erase backs off 10 s (wrap-safe, `smk_now_ms()`). "Connected" is `smkBleLinkUp()` in `BleHidGatt.swift`: true from the GAP LE connection-complete event until disconnection (or while `conHandle` is valid), not `conHandle` alone, which only becomes valid when the host enables the input report, after pairing. It runs outside any BTstack callback, so BTstack is never re-entered. Cost: a one-off main-loop stall per migration (about 25 ms on stm32wb, about 0.25 s of timeslots on the dk, 4 KB page = 85 pulses), only while disconnected; a connection arriving mid-erase waits for it. Residuals: a bank that never reads dirty-then-gets-erased in time (second migration within one connection) and the journal-page erase above. Build-only; hardware checks follow storage H3/H4.

**BLE bond persistence on the RP2040 family** (pico_w, pico2_w, smk_kbd_rp2040, ortho60_rp2040; hardware-unverified): uses pico-sdk's own `pico_btstack_flash_bank` (a `hal_flash_bank_t` over `flash_safe_execute`, which on these single-core builds just disables IRQs around each erase/program, the same discipline as `FlashBackend.swift`, so the two never overlap), not `FlashBankPair`. `ports/rp2040/CMakeLists.txt` sets `PICO_FLASH_BANK_TOTAL_SIZE=8192` and `PICO_FLASH_BANK_STORAGE_OFFSET=(PICO_FLASH_SIZE_BYTES-12288)` on the target: bank 0 at flash size − 12 KB, bank 1 at − 8 KB, keymap sector at − 4 KB (pico-sdk's default, size − 8 KB, would overlap the keymap) on the RP2040 boards. **RP2350 (pico2, pico2_w) leaves the last 4 KB sector free**, for erratum RP2350-E10 (RP2350 datasheet appendix D.2.1: an A2 bootrom mishandles a drag-and-dropped UF2 when the flash has a partition table, and the workaround is a leading UF2 block at `0x10ffff00` that wraps to the last sector of a smaller flash and erases it; A3 and later bootroms fix it, and picotool >= 2.1.0 tags the block so they ignore it, but an A2 chip, or a UF2 from an older picotool, still erases it). pico-sdk 2.2.0 has `PICO_RP2350_A2_SUPPORTED` on by default and then passes `--abs-block` to picotool (`tools/CMakeLists.txt`); the pico2 build's `smk_rp2040.uf2` was inspected and its first block is exactly that one (absolute family `0xe48bff57`, address `0x10ffff00`, 2 blocks). So on pico2/pico2_w the keymap sector is at flash size − 8 KB and (pico2_w) the bond banks at − 16 KB / − 12 KB; `platform/smk_flash_layout.h` holds the shared rule (`SMK_KEYMAP_STORE_OFFSET`, same condition as `btstack_flash_bank.h`) and the CMake bank offset (`SMK_BOND_OFFSET_FROM_END`) must match it. **A keymap stored on a pico2/pico2_w by earlier firmware sits in the last sector and is no longer read: the board falls back to the compiled-in default until the next upload (and a Pico 2 W's old bonds, at the old offsets, are likewise forgotten and must be re-paired).** `platform/smk_bond_tlv.c` `_Static_assert`s that the banks end exactly where the keymap sector begins. Resulting offsets: pico_w, smk_kbd_rp2040 and ortho60_rp2040 `0x1FD000`/`0x1FE000` (2 MB), pico2_w `0x3FC000`/`0x3FD000` (4 MB), keymap `0x3FE000`; the old pico2_w offsets were `0x3FD000`/`0x3FE000`. TLV setup: pico_w, pico2_w and the RM2 boards (smk_kbd_rp2040, ortho60_rp2040) link `pico_btstack_cyw43`, whose `btstack_cyw43_init()` (called by `cyw43_arch_init()`) installs the flash-bank TLV, `btstack_tlv_set_instance` and `le_device_db_tlv_configure`. **Before F2 pico_w and pico2_w did not link it at all, so `cyw43_arch_init()` never called `hci_init()` and BTstack had no transport; linking it also adds the CYW43 Bluetooth firmware blob, about +258 KB flash each, so their size rows jumped (see the sizes notes).** Plain pico/pico2 link none of it. Gate: `PASS bonds <target> ...` checks `btstack_tlv_set_instance`, `le_device_db_tlv_configure`, `btstack_tlv_flash_bank_init_instance` and `pico_flash_bank_instance` on the four boards and that none of the TLV/flash-bank symbols exist on pico/pico2.

**Hardware check (RP2040 bonds):** on a Pico W, pair with a host, reset the board, and reconnect without re-pairing. Then upload a keymap over USB and confirm the bond survives, and the other way round (upload, then pair, then confirm the keymap survives a reset). Repeat on smk_kbd_rp2040 and ortho60_rp2040.

- **stm32wb only:** `btstack_config.h` also defines `ENABLE_TLV_FLASH_EXPLICIT_DELETE_FIELD` (ECC double words are write-once). Boot ordering, both steps before any connection exists (CPU2 is still in reset, so the erases take the semaphore-2-only path): (1) `smk_bond_storage_init()` first reads the whole bond region once (`FlashBankPair.scrub()`, digest kept observable via `smk_bond_scrub_digest()`), so `withContents` erases any ECC-torn page *before* BTstack picks a bank (erasing the page of an already chosen bank would leave it headerless and lose the bonds on the next boot); (2) right after BTstack's TLV init, `smk_btstack_tlv_setup` blanks the bank BTstack is not using (`smk_bond_erase_spare_bank(1 - current_bank)`, a no-op if already blank), because BTstack's migration skips its erase when the target is blank, so the common migration needs no runtime erase. A later migration (the spare is dirty again) is covered by the idle spare erase described below, so it normally finds its target blank too. Residual: a migration that happens with a connection up and before the idle erase ran (a second migration inside one connection) still erases at runtime and CPU2 may refuse it.
- **nrf52840dk only:** BTstack's default delete layout (no explicit delete field), flash alignment 4; no CPU2, so none of the semaphore/boot-ordering facts above apply. Erases and programs go through the timeslot path (`FlashSync.swift`) once MPSL runs. A torn partial erase can leave cells that read 0xFF yet are under-erased, and BTstack skips its erase on a blank read, so every bank erase through `FlashBankPair` is journaled (`BondEraseJournal`, `Sources/SMKCore/FlashKeymapStore.swift`): a one-page journal at `0xFC000`, slots of two program units, "started" = `53 54 <bank> <~bank>`, "done" = `44 4E A5 5A` (padded with 0xFF to the program unit; 512 slots per page). A bank erase writes "started", erases, writes "done", so BTstack never writes into a bank before "done" is on flash. Recovery (`recoverInterruptedErase(currentBank:)`) runs after BTstack's TLV init, from `smk_bond_erase_spare_bank`: a last slot with "started" and no "done" gets its bank erased again (journaled, new slot) unless it is BTstack's current bank, in which case the erase had completed and BTstack already migrated bonds into it (a failed "done" write), so the record is only closed with a fresh slot. Residual: on a first boot with no valid bank, a torn bank-0 erase can become current (power loss during BTstack's own init erase of a non-blank page). A full page is erased and restarted at slot 0. Garbage records are ignored; if the journal cannot be written the erase still happens unjournaled. **Residual:** a power loss during the journal-page erase itself (about once per 512 bank erases). stm32wb passes no journal (`bondJournalRegion()` is nil, and `-DSMK_NO_BOND_JOURNAL` keeps the code out of its image): its double words are write-once under ECC and the scrub handles torn writes.

### Keymap Configuration

Every board's keymap — its GPIO matrix *and* its layers — lives in `boards/<name>.json` and is compiled at build time by `./generate_default_keymap.sh` into `Sources/SMKCore/DefaultKeymapGenerated.swift`'s `defaultKeymapBytes`. Edit the board file (or, for the three boards using `layersFrom`, `keymap.json`'s `layers` — its `matrix` object is read by nothing and editing it is a silent no-op) and re-run the script, then commit **both** regenerated files (`DefaultKeymapGenerated.swift` and `Tests/SMKCoreTests/BoardPayloadsGenerated.swift`) — the same generated-file pattern as `KeyCodesGenerated.swift`. `Main.swift` gets the layers via `LayerEngine.loadKeymap(binary:count:)` and the matrix via `Config(payload:)`, both from that one payload, so the two cannot disagree about how many rows and columns a board has.

The generated file is a `#if` chain over the same `SMK_BOARD_*` flags that used to select a board's string literal, with **smk_kbd as the `#else` fallback** — which is what the ESP32-C6 reference board takes (its `main/CMakeLists.txt` defines `SMK_BOARD_TEST_BOARD` only when Kconfig selects the test board) and what the host `swift test` build takes (no board flag is defined there). `hostBuildFallsBackToTheSmkKbdBoard` in `Tests/SMKCoreTests/BoardPayloadRoundTripTests.swift` pins that.

**Adding a board** means two edits, in this order: write `boards/<name>.json` (keys: `comment`, `board`, `define`, `matrix`, and either `layers` or `layersFrom`), then add its name to `BOARDS` in `generate_default_keymap.sh`. The list is ordered and the board with `"define": null` must be last — the generator refuses otherwise, since that entry becomes the `#else`.

`nrf52840dk`, `kbd_rp2040` and `smk_kbd` share one layout: their board files carry `"layersFrom": "keymap.json"` instead of a `layers` array, so the repo has one copy of that layout rather than three that can drift. Only their matrices differ.

`feather_nrf52840` compiles to a bare six-byte header with `layerCount == 0`. That is correct, not data loss: no matrix is wired to that board, so its JSON declared a 0x0 matrix, and `decodeKeymapPayload` deliberately refuses a *declared* layer over a 0x0 matrix (a six-byte payload claiming 200 empty layers would otherwise blank a working keyboard — see `KeymapBinary.swift`'s guard). `LayerEngine` then leaves `keymaps` empty, which for a board with no pins to scan is behaviourally identical to the `[[[]]]` the JSON used to declare.

**The matrix always comes from the compiled-in payload, never a stored one.** An uploaded keymap carries its own `rows`/`cols` header, and honouring it would let a configurator bug leave a board unable to scan even the keys needed to recover it. A stored keymap contributes layers and macros only.

**cJSON is gone from the firmware** as of the change that introduced `boards/`. There is no JSON parser on any target: `Config.fromJson` and `LayerEngine.loadKeymap(json:)`/`loadKeymap(cJsonStr:)` are deleted, `Sources/CJSON/` is deleted, and the dependency is out of `Package.swift`, `main/idf_component.yml` and all six port CMakeLists. Removing it saved **16–93 KB of `.text` per target** (measured before and after on all eleven builds — see `docs/superpowers/notes/2026-08-23-cjson-flash-sizes.md`). cJSON's own symbols were only 7.8 KB of that; the rest was newlib's floating-point conversion machinery, which cJSON dragged in transitively via `strtod`/`sprintf("%g")`. That is why the hand-rolled-CMake ports (STM32F4 −59%, SAMD21 −40%) saved far more than the RP2040 family (−18 KB, already on newlib-nano without float printf). Tests keep their readability through a **test-only** token→payload builder (`Tests/SMKCoreTests/PayloadBuilder.swift`), which is pinned byte-for-byte against the shell generator by `builderMatchesShellGenerator` — it is a fourth implementation of the payload format and would otherwise drift.

### Binary Keymap Payload Format

The runtime keymap store and the compiled-in default both hold a **version-2 binary payload**, not JSON. Full design rationale (the JSON-vs-binary size measurement, the decision to compile the whole keymap rather than enlarge storage, etc.) is in `docs/superpowers/specs/2026-08-21-binary-keymap-format-design.md` — what follows is the byte contract itself, reproduced in full rather than summarized, since a paraphrase is exactly what drifts out of sync silently. The configurator now has its own compiler for this format (`~/esp/smk_configurator/Sources/SMKConfigurator/Model/KeymapCompiler.swift`), and that repo's `CLAUDE.md` documents the contract from its side too. Neither copy is generated from the other, so treat both as hand-maintained prose that can drift: what actually pins the two implementations together is the configurator's `BinaryFormatAgreementTests`, which compiles `keymap.json` and compares the bytes against this repo's generated `DefaultKeymapGenerated.swift`. That test guards the **bytes**, not the documentation — a change to this table still has to be made in both files by hand.

```
header    rowCount(1) colCount(1) colsAreDriven(1)
          layerCount(1) macroCount(1) reserved(1)
          rows[rowCount](1 each)   GPIO numbers
          cols[colCount](1 each)
layers    layerCount * rowCount * colCount * 2 bytes
macros    macroCount entries
```

A cell is two bytes: an action tag, then its parameter.

| Tag | Action | Parameter |
|---|---|---|
| 0 | `none` | 0 |
| 1 | `key:` | HID usage |
| 2 | `mod:` | modifier bit |
| 3 | `mo:` | layer index |
| 4 | `tg:` | layer index |
| 5 | `trans` | 0 |
| 6 | `toggle_conn` | 0 |
| 7 | `macro:` | slot |

A compiled macro is `id(1) + nameLength(1) + name + stepCount(1) + steps`:

| step | opcode | layout |
|---|---|---|
| keystroke | `0x01` | `opcode(1) + mods(1) + keycode(1) + holdMs(2)` = 5 |
| delay | `0x02` | `opcode(1) + ms(2)` = 3 |
| layer | `0x03` | `opcode(1) + op(1) + index(1)` = 3 |
| text | `0x04` | `opcode(1) + delivery(1) + msPerChar(1) + length(1) + payload` = 4 + n |
| repeat | `0x05` | `opcode(1) + count(1) + bodyLength(2) + body` = 4 + body |

All multi-byte fields (`holdMs`, `ms`, `bodyLength`) are little-endian. `mods` bits 0–7 are `Modifier`'s declaration order (`leftCtrl, leftShift, leftAlt, leftGUI, rightCtrl, rightShift, rightAlt, rightGUI`) — the same bit order as a standard USB HID keyboard report, so a `mods` byte ORs straight into a report. `op` is `0x00` momentary (`"mo"`) / `0x01` toggle (`"tg"`). `delivery` is `0x00` keystrokes / `0x01` paste — paste is unimplementable board-side and the editor already refuses to save it, but the byte stays in the stride rather than churning a layout three implementations share.

**Four implementations of this format now exist, and nothing but tests keeps them agreeing** — a change to the tag table, the header layout, or the macro-step layout has to land in all four:
- `Sources/SMKCore/KeymapBinary.swift` — the decoder (`decodeKeymapPayload`)
- `generate_default_keymap.sh` — the build-time generator of every board's compiled-in payload
- `Tests/SMKCoreTests/PayloadBuilder.swift` — the **test-only** encoder that keeps the host tests readable. Pinned byte-for-byte against the generator by `builderMatchesShellGenerator`, which is the only thing stopping it drifting
- the configurator's compiler (`KeymapDocument` → binary payload) — lives in `~/esp/smk_configurator`

**The `init?(rawValue:)` landmine — read this before writing any decoder for this format.** `KeyCode` and `Modifier` both override their synthesized `rawValue` *getter* to return real HID usages / bit masks (`KeyCodesGenerated.swift:178`'s own warning comment; `Modifier.swift`), but the compiler still synthesizes `init?(rawValue:)` against **ordinal case position**, not the overridden value. `KeyCode(rawValue: 0x04)` returns whichever case sits fifth in declaration order (ordinal 4, zero-based), not `.a` — whose HID usage just happens to *be* `0x04`. Code that calls `KeyCode(rawValue: wireByte)` to decode a wire byte compiles cleanly and decodes every key wrong, with nothing to catch it short of hardware. `KeymapBinary.swift`'s private `keyCode(fromHIDUsage:)` / `modifier(fromBit:)` are the correct pattern instead: walk `T(rawValue: 0)`, `T(rawValue: 1)`, ... (a valid use of the synthesized initializer as a pure ordinal enumerator) and compare each candidate's real `.rawValue` against the wire byte, rather than ever passing a wire byte to `T(rawValue:)` directly.

**Frame version 2.** The 11-byte store frame (magic/version/length/CRC32, layout unchanged — see `KeymapFrame.swift`) bumps its version byte from 1 (JSON) to 2 (this binary payload). A version-1 frame — written by pre-this-change firmware — fails the version check and is rejected outright, falling back to the compiled-in default, the same safe path an already-corrupt frame takes. This *is* the whole migration story: the frame stays at the same offset and size, so an old frame fails a clean version check instead of being misread as garbage at a shifted offset.

**16 layers now fit.** The previously documented 16-layer ceiling (`LayerEngine` sizes `toggledLayers`/`momentaryCounts` at 16, and the configurator enforces `maxLayerCount = 16`) was never actually reachable at JSON's ~11.9 bytes/cell — real capacity topped out around five layers, and nothing reported the shortfall; a user just failed to upload. At two bytes/cell, for the smk_kbd board's 5×12 matrix: `6 (header) + 5 (rows) + 12 (cols) + (16 layers × 5 rows × 12 cols × 2 bytes) = 1,943 bytes`, against the existing 4,085-byte store (`smkKeymapMaxLen`) — all 16 layers fit with roughly 2 KB left over for macros.

**`AsciiKeycodes.swift` assumes US QWERTY** on the host — the board has no way to detect the host's actual keyboard layout, so a macro's "type this text" step types the wrong characters on a non-QWERTY host; this is the standard assumption boot-protocol keyboards make. It cannot be generated from `keycodes.json` the way `KeyCodesGenerated.swift` is: that manifest maps key *names* to HID usages and carries no shift state, so `'A'` vs `'a'` or `'!'` vs `'1'` have no entry there. It is hand-written and pinned by `AsciiKeycodesTests` against `KeyCode` so it can't silently drift from the generated vocabulary.

**`MacroPlayer.swift`** plays one macro back as HID reports, advanced once per scan tick from `Main.swift`'s main loop. Timing quantizes to the player's `tickMs` (`MacroPlayer(tickMs:)`, default 10; `Main.swift` passes `smkScanPeriodMs`, so wall-clock durations hold at any scan period) via `macroTicks(forMs:tickMs:)`, and **rounds milliseconds up**, so a sub-tick duration (e.g. 5 ms) still takes one tick rather than silently becoming zero. A keystroke or text-character hold is clamped to at least `smkMacroMinHoldMs` (10 ms) of wall-clock time, so a 1 ms hold is never a press a polling host or BLE interval could miss. A playing macro **owns the HID report** for every tick it plays — the scan loop substitutes `macroPlayer.tick()`'s report for the normal per-key report while a macro is active (`report = r` in the `.report` case), rather than merging the two. A macro runs **once per press, not repeatedly while the trigger key is held**: playback starts on the press edge (`KeyEventProcessing.swift`'s `macroEvents`), `MacroPlayer.start(_:)` is a no-op while one is already playing, and no `lastScan` reset happens when playback finishes — so a still-held macro key is already reflected in `lastScan` and does not look like a fresh press once the macro ends (this was tried the other way and reverted; see the comment at the `.finished` case in `Main.swift`).

**`CAPS` opcode `0x05`** (`smkKeymapOpCaps` in `KeymapProtocol.swift`) is a new upload-protocol packet type alongside BEGIN/CHUNK/COMMIT/ERASE that reports real per-port capacity — `macroBytes`, `macroSlots`, `keymapMaxLen` — so the configurator's capacity meter can show real numbers instead of a conservative floor estimate. Two of the reported values look like bugs but aren't:
- **`macroBytes` equals `keymapMaxLen`** — not a copy-paste error. Macros and layers share one budget inside the keymap payload rather than having a separate flash region, so there is no macro-only allowance to report; the board reports the shared ceiling and only the editor, which compiles the layers, knows how much of it is left for macros.
- **`macroSlots` is `255` (`UInt8.max`), not `256`**, even though a macro id is a full byte (0–255, 256 distinct values) — because the `macroSlots` field on the wire is itself one byte, which cannot represent 256. Understating by one is the safe direction (the editor refuses a 256th macro that would in fact have fit, rather than accepting one that doesn't exist), and 255 macros exhausts the shared byte budget many times over before the slot count would matter for any real keymap.

### RGB Backlight (opt-in, off by default)

`RGBLighting.swift` and `LedStripDriverRMT.swift` implement an SK6812MINI-E per-key RGB chain, but the stock smk_kbd board has no such chain (its only LED is a fixed charge-status indicator wired straight to the charger IC). Enable via `SMK_HAS_RGB_BACKLIGHT` in `idf.py menuconfig` if you wire one up yourself.

The RP2040 RM2 boards (smk_kbd_rp2040, ortho60_rp2040) have a real chain, so RGB is always on there (`LedStripDriverPIO.swift`, capped at 25 %). On ESP32-C6 it is gated two ways: compiled in only with `-DSMK_RGB_AVAILABLE` (`main/CMakeLists.txt`; the other RP2040 builds don't include `RGBLighting.swift` at all, so the `#if SMK_RGB_AVAILABLE` block in `Main.swift` compiles out there instead of failing a type lookup), and instantiated at runtime only if the Kconfig option is on. `SMK_RGB_GPIO` (default IO16, the PCB's documented spare pad) is checked against the matrix pins at boot; a collision (e.g. the old hardcoded GPIO0, which is ROW0) disables the chain with a log warning instead of corrupting the scan.

**Key action syntax:**
- `key:<char>` — standard keycode (e.g. `key:a`, `key:enter`)
- `mod:<name>` — modifier (e.g. `mod:leftShift`)
- `mo:<n>` — momentary layer (held = active)
- `tg:<n>` — toggle layer
- `trans` — transparent (fall through to lower layer)
- `toggle_conn` — switch between BLE and wired modes
- `none` — no action
