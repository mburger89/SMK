# Swift 6.4 adoption — gate sizes

flash = text+data, ram = data+bss (bytes). Cells: flash/ram.

| label | esp32c6 | pico | pico_w | pico2 | pico2_w | smk_kbd_rp2040 | nrf52840dk | feather_nrf52840 | samd21 | stm32f4 | stm32wb | ortho60_rp2040 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 6.3.1-reference | 709418/574262 | 76092/3680 | 185680/8044 | FAIL/FAIL | FAIL/FAIL | 207556/6656 | 319816/13312 | 279692/12116 | 67644/11856 | 66212/5656 | 253916/14700 |
| 6.4-baseline | 703520/574362 | 73384/3636 | 182772/8000 | 69064/3248 | 174028/7616 | 203864/6612 | 316112/13464 | 275924/12268 | 60916/12080 | 62460/5832 | 250340/14940 |
| phase0 | 703520/574362 | 73384/3636 | 182772/8000 | 69064/3248 | 174028/7616 | 203864/6612 | 316112/13464 | 275924/12268 | 60916/12080 | 62460/5832 | 250340/14940 |
| phase1-section | 703520/574362 | - | - | - | - | - | - | - | - | - | - |
| phase1-cdecl | 703518/574362 | 73368/3636 | 182748/8000 | 69056/3248 | 174012/7616 | 203840/6612 | 316048/13464 | 275860/12268 | 60852/12080 | 62444/5832 | 250260/14940 |
| phase1-extern | 703502/574362 | 73368/3636 | 182748/8000 | 69056/3248 | 174012/7616 | 203840/6612 | 316112/13464 | 275860/12268 | 60852/12080 | 62444/5832 | 250260/14940 |
| phase1 | 703502/574362 | 73368/3636 | 182748/8000 | 69056/3248 | 174012/7616 | 203840/6612 | 316112/13464 | 275860/12268 | 60852/12080 | 62444/5832 | 250260/14940 |
| phase2-pilot | - | - | - | - | - | - | - | - | - | 62364/5832 | - |
| phase2-wired | 703522/574362 | 73544/3636 | 182916/8000 | 69224/3248 | 174172/7616 | 204008/6612 | 316128/13464 | 275876/12268 | 60868/12080 | 62364/5832 | 250276/14940 |
| phase2a | 703522/574362 | 73544/3636 | 182916/8000 | 69224/3248 | 174172/7616 | 204008/6612 | 316128/13464 | 275876/12268 | 60868/12080 | 62364/5832 | 250276/14940 |
| phase2a-cmakefix | - | - | - | - | - | - | - | - | - | 62364/5832 | - |
| phase2 | 703556/574362 | 73768/3636 | 183140/8000 | 69432/3248 | 174388/7616 | 204232/6612 | 315632/13424 | 275508/12220 | 60900/11992 | 62252/5792 | 250004/14812 |
| phase2-settle-time | 703558/574362 | 73688/3636 | 183060/8000 | 69376/3248 | 174332/7616 | 204152/6612 | 315712/13424 | 275588/12220 | 60916/11992 | 62284/5792 | 250036/14812 |
| phase3-bitset | 703558/574362 | 73704/3636 | 183076/8000 | 69392/3248 | 174348/7616 | 204168/6612 | 315712/13424 | 275588/12220 | 60932/11992 | 62284/5792 | 250036/14812 |
| phase3-hid | 703868/574338 | 73952/3636 | 183332/8000 | 69016/3248 | 173956/7616 | 204432/6612 | 315880/13400 | 275756/12196 | 60956/11968 | 62420/5768 | 250204/14788 |
| phase3-scan | 703904/574338 | 73992/3636 | 183380/8000 | 69288/3248 | 174204/7616 | 204512/6612 | 315832/13400 | 275708/12196 | 61052/11968 | 62420/5768 | 250204/14788 |
| phase3-decoder | 704512/574338 | 74568/3636 | 183948/8000 | 70024/3248 | 174964/7616 | 205040/6612 | 316408/13400 | 276284/12196 | 61548/11968 | 62964/5768 | 250764/14788 |
| phase3-frame | 704760/574338 | 74728/3636 | 184108/8000 | 70176/3248 | 175116/7616 | 205200/6612 | 316472/13400 | 276348/12196 | 61628/11968 | 63044/5768 | 250828/14788 |
| phase3-buffers | 703568/578610 | 74728/3636 | 184004/8012 | 70176/3248 | 175012/7628 | 205080/6624 | 316088/13656 | 276028/12460 | 61628/11968 | 63044/5768 | 250588/14796 |
| phase3 | 703568/578610 | 74728/3636 | 184004/8012 | 70176/3248 | 175012/7628 | 205080/6624 | 316088/13656 | 276028/12460 | 61628/11968 | 63044/5768 | 250588/14796 |
| 6.4.2-check | 688858/545886 | 74728/3636 | 184004/8012 | 70176/3248 | 175012/7628 | 205080/6624 | 319128/13744 | 279876/12536 | 62632/11976 | 65604/5792 | 253708/14828 |
| 6.4.2-sdk-2026-11-16 | 688858/545886 | 74728/3636 | 184004/8012 | 70176/3248 | 175012/7628 | 205080/6624 | 319128/13744 | 279876/12536 | 62632/11976 | 65604/5792 | 253708/14828 |
| phase4-storage | 689480/545982 | 75448/3660 | 184716/8036 | 70752/3272 | 175588/7652 | 205896/6648 | 319592/13848 | 280340/12648 | 63208/12080 | 66052/5896 | 254172/14924 |
| phase4-transport | 687220/545876 | 75872/3660 | 185492/8036 | 71112/3272 | 176268/7652 | 206672/6648 | 320040/12664 | 149316/7096 | 63436/11288 | 66248/5024 | 254604/13908 |
| phase4-led | 687976/545876 | 75888/3660 | 185508/8036 | 71128/3272 | 176284/7652 | 207192/6648 | 320040/12664 | 149316/7096 | 63436/11288 | 66248/5024 | 254604/13908 |
| phase4-own | 687976/545876 | 75888/3660 | 185508/8036 | 71128/3272 | 176284/7652 | 207192/6648 | 320040/12664 | 149316/7096 | 63436/11288 | 66248/5024 | 254604/13908 |
| 6.4.2-phase4 | 687976/545876 | 75888/3660 | 185508/8036 | 71128/3272 | 176284/7652 | 207192/6648 | 320040/12664 | 149316/7096 | 63436/11288 | 66248/5024 | 254604/13908 |
| 6.4.2-latency | 689398/545896 | 76112/3660 | 187300/8080 | 71272/3272 | 177924/7696 | 209216/6692 | 321280/12720 | 149836/7152 | 63972/11304 | 66800/5032 | 255644/13972 |
| phase-battery | 689398/545896 | 76112/3660 | 187300/8080 | 71272/3272 | 177924/7696 | 209216/6692 | 321280/12720 | 149836/7152 | 63972/11304 | 66800/5032 | 255644/13972 |
| 6.4.2-battery-idle | 690938/545920 | - | - | - | - | - | - | - | - | - | - |
| 6.4.2-battery-dfs | 696250/578854 | - | - | - | - | - | - | - | - | - | - |
| 6.4.2-battery-light | 719198/579232 | - | - | - | - | - | - | - | - | - | - |
| 6.4.2-battery-light-usb | 718942/579208 | - | - | - | - | - | - | - | - | - | - |
| 6.4.2-perf | 668008/545484 | 44996/3608 | 99780/8008 | 42896/3220 | 96636/7628 | 113552/6636 | 128192/10288 | 37404/4912 | 48232/9452 | 30688/3188 | 87088/11524 |
| 6.4.2-perf-esp-size | 558188/477278 | - | - | - | - | - | - | - | - | - | - |
| review-fixes | 668184/545484 | 44996/3608 | 99668/8008 | 42896/3220 | 96532/7628 | 113440/6636 | 128080/10288 | 37404/4912 | 48232/9452 | 30688/3188 | 86992/11524 |
| storage-A | 668184/545484 | 44996/3608 | 99668/8008 | 42896/3220 | 96532/7628 | 113440/6636 | 128080/10288 | 37404/4912 | 50892/9436 | 33204/3172 | 86992/11524 |
| storage-B | 668184/545484 | 44996/3608 | 99668/8008 | 42896/3220 | 96532/7628 | 113440/6636 | 128080/10288 | 37404/4912 | 50892/9436 | 33204/3172 | 93968/10696 |
| storage-AB-fixes | 668184/545484 | 44996/3608 | 99668/8008 | 42896/3220 | 96532/7628 | 113440/6636 | 128080/10288 | 37404/4912 | 50988/9436 | 33252/3172 | 94096/10704 |
| storage-C | 668184/545484 | 44996/3608 | 99668/8008 | 42896/3220 | 96532/7628 | 113440/6636 | 136380/9460 | 39872/4896 | 50988/9436 | 33252/3172 | 94096/10704 |
| 6.4.2-storage | 668184/545484 | 44996/3608 | 99668/8008 | 42896/3220 | 96532/7628 | 113440/6636 | 136332/9460 | 39584/4896 | 50988/9436 | 33252/3172 | 94096/10704 |
| storage-F2 | 668184/545484 | 44996/3608 | 358084/10332 | 42896/3220 | 354508/9952 | 115680/6664 | 136332/9460 | 39584/4896 | 50988/9436 | 33252/3172 | 94096/10704 |
| 6.4.2-bonds | 668184/545484 | 44996/3608 | 358084/10332 | 42896/3220 | 354508/9952 | 115680/6664 | 136332/9460 | 39584/4896 | 50988/9436 | 33252/3172 | 94096/10704 |
| followups | 668264/545484 | 45440/3596 | 358520/10320 | 43372/3208 | 354960/9940 | 116164/6652 | 136960/9460 | 40212/4896 | 51264/9436 | 33684/3180 | 94752/10712 |
| followups2 | 668264/545484 | 45576/3596 | 358656/10320 | 43524/3208 | 355112/9940 | 116292/6652 | 136960/9460 | 40212/4896 | 51264/9436 | 33684/3180 | 94896/10720 |
| merge-main | 668264/545484 | 45576/3596 | 358656/10320 | 43524/3208 | 355112/9940 | 116292/6652 | 137044/9460 | 37720/4884 | 51264/9436 | 33684/3180 | 94896/10720 |
| followups3 | 668264/545484 | 45576/3596 | 358680/10324 | 43676/3208 | 355296/9944 | 116332/6660 | 138884/9508 | 37720/4884 | 51264/9436 | 33700/3180 | 95280/10760 |
| wb-mailbox | 668264/545484 | 45576/3596 | 358680/10324 | 43676/3208 | 355296/9944 | 116332/6660 | 138884/9508 | 37720/4884 | 51264/9436 | 33700/3180 | 95664/10864 |
| pre-rm2 | 668264/545484 | 45576/3596 | 358680/10324 | 43676/3208 | 355296/9944 | 116332/6660 | 138884/9508 | 37720/4884 | 51264/9436 | 33700/3180 | 95280/10760 |
| 6.4.2-rm2 | 668264/545484 | 45576/3596 | 358680/10324 | 43676/3208 | 355296/9944 | 362212/10348 | 138884/9508 | 37720/4884 | 51264/9436 | 33700/3180 | 95664/10864 | 362436/10348 |

**2026-11-16, re-baseline.** The `6.4.2-check` and `6.4.2-sdk-2026-11-16` rows were built with Swift 6.4.2 on freshly re-cloned SDKs, now pinned in CLAUDE.md under Prerequisites → "Pinned SDK versions". The repo tree matched `phase3`. Five targets diverged from `phase3`, and none of it is Swift:
- The Pico family (bundled TinyUSB) is byte-identical, so Swift 6.4.2 codegen didn't change.
- stm32f4 is +2,560. TinyUSB HEAD (052ae5a) accounts for 1,152 of it versus its 2026-10-29 commit (bcdd5ef): a new `usbd_process_event` / `tud_task_stop` / endpoint-abort path in the device core and dwc2. CMSIS_6 accounts for 0. The rest is unattributed: the pre-reinstall checkouts were never recorded.
- esp32c6 is about 2 % smaller on a fresh ESP-IDF v6.0.1 install.

The size gate compared against `6.4.2-sdk-2026-11-16` through Phase 4 (`tools/build_all.sh --against` overrides).

**2026-11-16, Phase 4 (`phase4-storage`, `phase4-transport`, `phase4-led`, `phase4-own` rows).** `KeymapStorage`, `HIDTransport`/`TransportRouter`, `LEDChain` and the `~Copyable` `FlashWriteCriticalSection` landed. `phase4-transport` first failed stm32f4 RAM (+2.9 %); instead of the plan's generic fallback, the cause was fixed at the linker (below), so no generic fallback was needed.
- **`.data.rel.ro` now stays in flash** on the hand-written ARM linker scripts (and nrf52840 via `ports/nrf52840/linker/data_rel_ro_flash.ld`). RAM against the `6.4.2-sdk-2026-11-16` row: stm32f4 5792 -> 5024, samd21 11976 -> 11288, stm32wb 14828 -> 13908, nrf52840dk 13744 -> 12664. This held even with the new protocol witness tables.
- **feather_nrf52840 flash 279876 -> 149316.** Nothing references `init_ble_hid()` there any more (`makeBleTransport()` returns nil), so its unreferenced BLE stack is no longer linked.
- `6.4.2-phase4` is the post-Phase-4 baseline (same tree and numbers as `phase4-own`). The size gate compares against it from now on, so the RAM headroom the linker fix created doesn't hide later growth.

**2026-11-16, key latency (`6.4.2-latency` row; the gate run's `phase-latency` row, renamed).** 1 ms scan clock on the ARM ports, eager debounce, report FIFO / `send -> Bool`, BLE connection-parameter request (BTstack), SysTick clock, USB `bInterval` 1. All targets stayed within the +2 % limit against `6.4.2-phase4` (largest: pico_w flash +1,792 B = +0.97 %, smk_kbd_rp2040 flash +2,024 B = +0.98 %, pico2_w +1,640 B = +0.93 %). RAM grew by 0-64 B per target (static state: the pacer, the SysTick counter, the BTstack report queue). The trace is compiled out in these numbers (no `LatencyTrace`/`smkLatencyStats` symbol in any gate ELF). The size gate compares against `6.4.2-latency` from now on: every target's size moved here (busy loops deleted, SysTick and the queue added), so later items must not compare against `6.4.2-phase4`.


**2026-11-17, smk_kbd battery (`phase-battery` row).** Idle scan, BLE idle latency, change-only battery notifications and the opt-in PM modes landed, all default off. The default gate build is byte-for-byte the same size on all eleven targets as `6.4.2-latency` (esp32c6 689398/545896): the new code is compiled out, so the `+2 %` check against `6.4.2-latency` measures nothing but that. The `6.4.2-battery-*` rows are informational (esp32c6 only, built by hand from `tools/sdkconfig.battery_{idle,dfs,light,light_usb}`, not gated): `idle` +1,540 B flash over default; `dfs` adds `esp_pm` (+5.3 KB flash, +33 KB RAM, which is mostly the IRAM/DRAM it pulls in); `light` adds tickless idle, BLE sleep, `ESP_PHY_MAC_BB_PD` (+23 KB flash over dfs). `light` and `light_usb` differ only by the USB-guard option. The idle probe symbol `$e9smk_swift9IdleProbeV13anyKeyPressed16leaveColumnsHighS2b_tF` was disassembled by hand on the `idle` overlay: it calls `$e9smk_swift0A11SettleDelayyyF` on both orientations, so the settle wait survived. Not added to `tools/poll_functions.txt` (the symbol does not exist in the default gate build).

**2026-11-17, flash/RAM cuts (`6.4.2-perf` baseline, identical to the gate run, `6.4.2-perf-esp-size` informational).** No behaviour change; the gate now compares against `6.4.2-perf`. Flash bytes per cut, each measured on its own gate build, against `6.4.2-latency` (cuts are cumulative in this order):
- **C at `-Os` + per-function sections** (nrf52840dk, feather, stm32f4, stm32wb, samd21): 321280->161749, 149836->51301, 66800->44588, 255644->120376, 63972->52152.
- **newlib-nano** (same five; ram too): 157768/10288, 47352/4912, 40636/3188, 116364/11528, 48440/9452 (stm32f4 ram 5032->3188).
- **RP2040 family `-Os` (MinSizeRel), nano, no float in pico_printf**: pico 76112->55884, pico_w 187300->126760, pico2 71272->52848, pico2_w 177924->122296, smk_kbd_rp2040 209216->143988 (the -O3 default was the bulk).
- **BTstack logs off** (BLE targets): nrf52840dk 157768->138444, stm32wb 116364->97036, pico_w 126760->110668, pico2_w 122296->106588, smk_kbd_rp2040 143988->124400. feather has no BLE (unchanged 47352).
- **No Swift `String` on the shipped path + `defaultKeymapBytes` as InlineArray** (together, final rows): nrf52840dk 138444->128192, feather 47352->37404, stm32f4 40636->30688, stm32wb 97036->87088, samd21 48440->48232 (excluded by design), pico 55884->44996, pico_w 110668->99780, pico2 52848->42896, pico2_w 106588->96636, smk_kbd_rp2040 124400->113552, esp32c6 689398->668008 (-21.4 KB, ram 545896->545484). Appendix-B relocation scan after the change: no String/UTF-8 symbol is referenced from any app function on any target except samd21's debug probe.
Final vs `6.4.2-latency`: esp32c6 -3.1 %, pico -40.9 %, pico_w -46.7 %, pico2 -39.8 %, pico2_w -45.7 %, smk_kbd_rp2040 -45.7 %, nrf52840dk -60.1 %, feather -75.0 %, samd21 -24.6 %, stm32f4 -54.1 %, stm32wb -65.9 %. Real static SRAM (informational `sram=` in the gate log): pico 11384, pico2 11880, pico_w 16468, pico2_w 17000, smk_kbd_rp2040 15008, nrf52840dk 43056, feather 37680, samd21 9436, stm32f4 3188, stm32wb 11524, esp32c6 20844 (the gated esp32c6 `ram` includes a 512 KB `.flash_rodata_dummy`; the RP2040 family's gated `ram` omits `.data`).
`6.4.2-perf-esp-size` is esp32c6 built with the opt-in `tools/sdkconfig.size` overlay (IDF `-Os`, silent assertions, no err-name table, NimBLE central/observer/err-name off): 558188/477278, real DRAM 18172 B, i.e. a further -109.8 KB flash (-16.4 %) once the hardware checks pass. Not gated. The design's Step 6b (Swift `.data.rel.ro` to flash via `main/linker.lf`) was dropped: IDF's `.dram0.data` catch-all claims it first, so the mapping was inert (0x348 B stayed in DRAM).

`review-fixes` (independent-review fixes): esp32c6 +176 B flash (one-buffer `kbLogRc`, resync/retry code), and -96..-112 B on the BLE ARM ports (pico_w, pico2_w, smk_kbd_rp2040, nrf52840dk, stm32wb) because the BTstack connection-parameter request is now behind `SMK_BLE_FAST_CONN_PARAMS` (default off). Everything else is unchanged.

**2026-11-26, flash-backed keymap store (`6.4.2-storage` baseline, the gate's default row until `6.4.2-bonds`).** Growth from `6.4.2-perf` (flash/ram, bytes): esp32c6 +176/+0, pico +0/+0, pico_w -112/+0, pico2 +0/+0, pico2_w -104/+0, smk_kbd_rp2040 -112/+0, nrf52840dk +8140/-828, feather_nrf52840 +2180/-16, samd21 +2756/-16, stm32f4 +2564/-16, stm32wb +7008/-820. The ports with a store grew by the shared `FlashKeymapStore` plus a backend (stm32wb and nrf52840dk also carry persistent bonds and the CPU2 or MPSL-timeslot flash path; the ram drops come from the old stub's static buffer going away). esp32c6 +176 is the earlier review-fixes change, and the RP2040 family's small shrink is also not from this work. `6.4.2-perf` stays as the pre-storage reference row.

**2026-11-27, RP2040 bond persistence (`6.4.2-bonds` baseline, the gate's default row until `6.4.2-rm2`).** Growth from `6.4.2-storage` (flash/ram, bytes): pico_w +258416/+2324, pico2_w +257976/+2324, smk_kbd_rp2040 +2240/+28; every other target unchanged. pico_w and pico2_w now link `pico_btstack_cyw43`, which brings the CYW43 Bluetooth firmware blob and the HCI transport: before this they had no BTstack transport at all (`cyw43_arch_init()` never called `hci_init()`), so the jump is the cost of their BLE existing, not overhead. smk_kbd_rp2040 grew by pico-sdk's flash bank and the TLV. `6.4.2-storage` stays as the pre-bonds reference row.

**2026-12-24, STM32WB clean-room mailbox (`wb-mailbox`).** Only stm32wb changed from `followups3`: 95280/10760 -> 95664/10864 (+384/+104 B), from replacing ST's IPCC transport layer with Swift (`WbMailbox`, `WbShci`, `BleHidWb`, SMKCore `WbMailboxCodec`/`WbMailboxLogic`) plus the AN5289 review fixes (semaphore 5, event copies on the stack, response at offset 0 or 8), the final-review queue/buffer checks, and no controller-to-host flow control on stm32wb (-308 B). Every other target is byte-identical.

**2026-12-24, RM2 radio boards (`6.4.2-rm2` baseline, now the gate's default row).** smk_kbd_rp2040 changes from `pre-rm2` by +245896/+3688 (flash/ram, bytes; 116332/6660 -> 362228/10348): Rev B's RM2 module uses the CYW43 firmware blob and driver (`pico_btstack_cyw43`) in place of the Rev A UART radio path. ortho60_rp2040 is new (362252/10348); this is the first row with an ortho60_rp2040 cell, so the gate printed `SKIP size` for it against older rows. Every other target is unchanged from `pre-rm2`. This row also resets the drift pico2 and nrf52840dk had accumulated against `6.4.2-bonds` (about 1.8 %). `6.4.2-bonds` stays as the reference row. The row was re-recorded after merging #19, so stm32wb includes the Swift mailbox (95280/10760 -> 95664/10864); smk_kbd_rp2040 (-16 B flash) and ortho60_rp2040 (+184 B flash) also changed, from the final-review fixes (ortho60 VLED off while dark, bounded release retry) that came after the first recording, so the figures for those two boards earlier in this paragraph are the first recording's.
