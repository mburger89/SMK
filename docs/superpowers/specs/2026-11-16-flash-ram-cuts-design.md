# Flash / RAM cuts with no behaviour change — design

Date: 2026-11-16. Status: design, not implemented. Branch base: `swift-6.4-adoption` @ 4142160 (Phase 4).
Runs AFTER the latency and battery items. Everything here was measured on the Phase-4 tree
(`build_gate/<target>/`, the `6.4.2-phase4` row). The implementer MUST re-measure on the then-current tree
before and after each step (method in "Method", script in Appendix A) — the numbers below are the
expected shape, not a contract.

## 1. Intent

The gate numbers are dominated by things this repo never decided on:

1. The four hand-rolled ARM ports (nrf52840, feather_nrf52840, stm32f4, stm32wb) compile **all C at `-O0`**
   (no `-O`, `CMAKE_BUILD_TYPE` empty) and, except samd21, **without `-ffunction-sections`**, so
   `--gc-sections` can only drop whole object files. That is TinyUSB, BTstack, ST's IPCC layer, nRF glue.
2. They link **full newlib** (not nano). Full `_vfprintf_r`/`_svfprintf_r`/`_dtoa_r` is 28 KB on the BTstack
   ports, and `__malloc_av_`+`_impure_data`+`__sf` is ~1.8 KB of RAM on every ARM target.
3. BTstack has `ENABLE_LOG_INFO/ERROR` on although **nobody ever calls `hci_dump_init`**, so every `log_info()`
   is dead weight: 10-14 KB of format strings plus call sites per BLE target. This is also the only thing
   that pulls `printf`/`vsnprintf` into the nrf/stm32wb builds.
4. Swift `String` machinery is linked into every target for three trivial reasons (macro text decoding,
   ternary `kb_log(cond ? "a" : "b")`, `Array("x".utf8)`): 8-10 KB on ARM, ~20 KB on esp32c6.
5. esp32c6 builds ESP-IDF at `-Og` (`CONFIG_COMPILER_OPTIMIZATION_DEBUG`), with assertion text, NimBLE
   central/observer/GATT-client code a peripheral-only keyboard never runs.
6. Swift static data (`.data.rel.ro`) is still copied to RAM on esp32c6 and on the pico-sdk family.

None of these change what the firmware does. The goal is to take them, rank by bytes vs risk, and re-baseline.

## 2. Goals / non-goals

Goals
- Cut flash on every target, RAM where there is a real static-RAM cost, with no change to HID, BLE, USB,
  scan-loop, macro, keymap-store or battery behaviour.
- Every change is independently revertible (one commit each) and build-verified by the gate.
- Finish with a new baseline row and the gate pointed at it.

Non-goals / out of scope (see section 8 for why each was rejected)
- Anything that changes BLE parameters, buffer counts, PHYs, bonding, sleep/PM, panic output, log output the
  user reads on the monitor, USB descriptors, stack/heap sizes.
- samd21 `String` removal (its `smk_debug_probe` and `UartDebug.swift` deliberately use `String`; revisit when
  USB enumeration works).
- Anything needing hardware to size (stack high-water, heap high-water).

## 3. Facts verified (file:line, measured)

### 3.1 Gate and measurement facts
- `tools/build_all.sh:16` `AGAINST="6.4.2-phase4"`; `:53` esp32c6 builds with `idf.py -B "$d" -DIDF_TARGET=esp32c6 build`.
  **The gate's esp32c6 build is not hermetic**: `idf.py -B` still reads/writes the project-root `sdkconfig`
  (gitignored, dated Nov 16 08:09). I checked every key in `sdkconfig.defaults` against it: all match, so the
  baseline is valid, but after any edit to `sdkconfig.defaults` the stale root `sdkconfig` silently wins and the
  edit is inert. Fix in step 1.
- esp32c6 gate "ram" 545,876 = 21,244 B real (`.dram0.data` 11,564 + `.dram0.bss` 9,680) + 524,288 B
  `.flash_rodata_dummy` (an address-space placeholder; `size -B` counts it as bss). The +2 % RAM check on
  esp32c6 therefore tolerates +10.9 KB of real growth. Not changing the metric (history comparability), but
  Step 9 prints the real figure in the log.
- RP2040/RP2350 gate "ram" **understates** real SRAM: pico-sdk's `.data` section is flagged `READONLY, CODE`
  (it holds RAM-resident time-critical code), so `size -B` files its 7,040 B (pico) under text, not data
  (`size -B pico` = text 75872 data 16 bss 3644). Real static SRAM on pico is ~10.7 KB, not 3.6 KB.
  Of the 7,040 B: 5,856 B is RAM-resident SDK code (`dcd_rp2040_irq` 1352, `__malloc_av_` 1032, `_impure_data`
  512, mutex/flash helpers), 1,103 B is Swift `V` data (279 B of that is `defaultKeymapBytes`).
- My probes reproduce the gate exactly: relinking/recompiling the gate objects with *unchanged* flags gives
  stm32f4 66248/5024, nrf52840dk 320040/12664, samd21 63436/11288, pico 75888/3660 — so deltas below are
  trustworthy for the C/link side. Swift objects were not rebuilt (Swift changes are estimated from symbol sizes).

### 3.2 C compile flags per target (from `build.ninja`)
| target | C flags today | file:line |
|---|---|---|
| nrf52840dk, feather_nrf52840 | `-std=gnu11 -mcpu=cortex-m4 -mthumb -mfloat-abi=soft ...` : **no -O (=-O0), no function/data sections** | `ports/nrf52840/CMakeLists.txt:80-81` |
| stm32f4 | same, **-O0, no sections** | `ports/stm32f4/CMakeLists.txt:47,53` |
| stm32wb | same, **-O0, no sections** | `ports/stm32wb/CMakeLists.txt:57,60` |
| samd21 | `-O0`, has `-ffunction-sections -fdata-sections` | `ports/samd21/CMakeLists.txt:48-49` |
| pico, pico_w, pico2, pico2_w, smk_kbd_rp2040 | `CMAKE_BUILD_TYPE=Release` = `-g -O3 -DNDEBUG`, sections on | `ports/rp2040/CMakeLists.txt:53` (`project()`), cache |
| esp32c6 | IDF `-Og` (`CONFIG_COMPILER_OPTIMIZATION_DEBUG=y`), Swift `-Osize` | `sdkconfig`, `main/CMakeLists.txt:202` |
Swift is already `-Osize -wmo -function-sections` everywhere (`ports/*/CMakeLists.txt`, `main/CMakeLists.txt:202-209`).

### 3.3 libc
- stm32f4/stm32wb/samd21 link `--specs=nosys.specs` only (`ports/stm32f4/CMakeLists.txt:53`, wb `:60`, samd21 `:49`);
  nrf has no specs; pico-sdk links nosys too. All use **full newlib**. RAM: `__malloc_av_` 1032 B, `_impure_data` 512 B,
  `__sf` 312 B (+ `__global_locale` 596 B on nrf/wb) — verified with `nm -S`.
- `kb_log` is already a no-op C function on nrf (`ports/nrf52840/platform/platform_glue.c:41`), stm32f4 (`:32`),
  stm32wb (`:36`); samd21 forwards to the UART probe (`:128`); RP2040 calls `printf("[SMK] %s\n")`
  (`ports/rp2040/PlatformConfig.swift:17`) into a stdio with **no driver** (`stdio_usb_init` is 4 bytes because
  `CFG_TUD_CDC 0`, `ports/rp2040/platform/tusb_config.h:41`; `pico_enable_stdio_uart 0`, `ports/rp2040/CMakeLists.txt:204-205`).
  So the 28 KB of printf in nrf52840dk/stm32wb comes only from BTstack: `btstack_util.c` + `hci_dump_embedded_stdout.c`
  are the only objects with undefined `printf`/`vsnprintf` (checked with `nm -u` over every object).
- esp32c6 uses picolibc (not newlib); n/a.

### 3.4 BTstack logging
- `ENABLE_LOG_INFO`, `ENABLE_LOG_ERROR`, `ENABLE_PRINTF_HEXDUMP` defined in `ports/nrf52840/platform/btstack_config.h:15-17`,
  `ports/stm32wb/platform/btstack_config.h:21-23`, `ports/rp2040/platform/btstack_config.h:12-14`.
- `grep hci_dump_init` over `ports/` and `Sources/`: **no hits**. `~/btstack/src/hci_dump.c:74`: with no implementation
  installed `hci_dump_log` returns immediately. So the logs are runtime no-ops with format strings and call sites.
- Format strings containing `%` in rodata/text: nrf52840dk 13,890 B (295 strings), stm32wb 13,878 B, pico_w 9,909 B;
  plain pico 149 B.
- `hci_dump_embedded_stdout.c:53` errors out if `ENABLE_PRINTF_HEXDUMP` is undefined, so keep that define (or drop the file
  from `ports/nrf52840/CMakeLists.txt:361` / `ports/stm32wb/CMakeLists.txt:347`). Plan keeps the define; `-ffunction-sections`
  then lets the linker drop `printf_hexdump` and the stdout dumper because nothing references them (verified by the probe).

### 3.5 Swift `String` users (all verified by scanning relocations in the Swift objects)
String/Unicode symbols: pico 10,316 B, stm32f4/nrf/wb 8,412 B, samd21 13,902 B, esp32c6 16,250 B (+ 4,042 B integer-to-ASCII).
Callers from app code:
1. `Sources/SMKCore/KeymapBinary.swift:129` `case text(String, msPerChar:)` and `:355` `String(decoding:as:UTF8.self)`
   (pulls `validateUTF8`, `repairUTF8`, `_StringGuts.grow`...). `MacroStep: Equatable` (`:127`) also makes the synthesized `==`
   compare Strings (`_stringCompareInternal`, NFC/NFD normalizer code on pico).
2. `Sources/SMKCore/MacroPlayer.swift:343` `Array(string.utf8)` into `leafTextBytes: [UInt8]` (`:110`).
3. `Sources/smk/Main.swift:200` and `:354`: `kb_log(cond ? "A" : "B")`. A ternary of literals cannot become a
   `UnsafePointer<CChar>` constant, so Swift goes through `String.utf8CString` (symbol `$eSS11utf8CStrings15ContiguousArrayVys4Int8VGvg`
   referenced from `app_main_swift`).
4. esp32c6 only: `Sources/smk/BleHelper.swift:51-56` `kbLogDbg(_ s: String)` + interpolations at `:334,:344,:357`;
   `:92-94` `Array("...".utf8) + [0]`.
5. nrf52840: `ports/nrf52840/BleHidSdc.swift:145` `Array("sdc".utf8) + [0]` (initializer references `_copyCollectionToContiguousArray ... UTF8View`).
6. samd21 (excluded): `ports/samd21/UartDebug.swift:102-129`, `ports/samd21/UsbHid.swift:106,156` (bring-up probe, intentionally String).
The Unicode linker stubs (`ports/common/embedded_swift_glue.c`, `Sources/components/kb_main.c`) exist because of this; keep them
as a safety net.
Observable text behaviour to preserve: `MacroPlayer.beginValidatedTextChar` (`MacroPlayer.swift:~476`) aborts the whole macro at the
first byte `asciiKeystroke` cannot map. A repaired invalid UTF-8 sequence (`EF BF BD`) and the raw invalid byte are both unmappable
at the same index, and valid multi-byte UTF-8 is byte-identical either way, so typing/abort behaviour is identical.

### 3.6 Static data placement
- `defaultKeymapBytes` (`generate_default_keymap.sh:208` emits `let defaultKeymapBytes: [UInt8] = [`) is a static array object in
  `.data.rel.ro`/`.data`: 279 B on esp32c6 (`d` in `.dram0.data`), 279 B on pico family (`V`, copied to SRAM), already flash on
  nrf/stm32/samd21 after commit 9ddaafc ('r'/'t'). Probe with swiftc 6.4.2 (`armv6m`/`armv7em`, Embedded, `-Osize`): the same bytes as
  `InlineArray<N, UInt8>` land in `.rodata` (`R`), a 1,943-element literal compiles in 0.16 s and stays a pure `.rodata` blob.
- esp32c6: `.data.rel.ro` from `libmain.a(smk_swift.o)` is 0x4ec = 1,260 B in DRAM (map line ~21070). `main/linker.lf` only maps
  `.swift5_*` metadata sections into `flash_rodata`.
- pico-sdk: `memmap_default.ld:164` `*(.data*)` swallows `.data.rel.ro*`, so the Phase-4 fix (9ddaafc) does apply in principle, but only
  ~0.8 KB (824 B of `V` objects besides the keymap) and would need forked copies of two pico-sdk scripts (RP2040 and RP2350).
  Evaluated and rejected (section 8).

### 3.7 esp32c6 composition (ELF `size -A`, map)
`.flash.text` 520,112 + `.iram0.text` 75,100 + `.flash.rodata` 80,628 + `.dram0.data` 11,564 (+ debug). Archives:
libble_app (BLE controller blob) ~238 KB, libbt (NimBLE host) ~125 KB, libmain (Swift) 52 KB, libesp_hw_support 42 KB,
libphy 30 KB, libspi_flash 19 KB, libnvs_flash 18 KB, libfreertos 17.5 KB. Rodata strings: `E (`/`W (`/`I (` log formats 10.6/2.4/5.2 KB,
assertion expressions 7.1 KB, source paths 5.1 KB, NimBLE/BLE names ~14 KB. `esp_err_msg_table` 1.7 KB. Not linked: esp_wifi, nimble_hidh,
esp_hidh (so the GATT client is unused by this firmware today). `-Og` vs `-Os` on the real compile commands (`compile_commands.json`),
.text+.literal+.rodata per object: ble_gap 23001->19041, ble_sm 13957->11801, ble_att_svr 11243->9275, ble_gatts 8369->6727,
ble_svc_hid 4505->3117, nimble_hidd 6115->5305, tasks.c 15198->13242, queue.c 7794->6847, nvs_page 6823->6165 (8-31 %, typically 12-17 %).

## 4. Measured effect (probes on the Phase-4 objects)

Probe = recompile the target's C sources with the new flags into scratch, relink with the gate's own link line (Appendix A).
"Combined" = new C flags + `--specs=nano.specs` + BTstack logs off (BLE targets). Swift-side changes (String removal, InlineArray) are
NOT in these numbers.

| target | phase4 flash/ram | flags only | + nano | + BTstack logs off (combined) | combined delta |
|---|---|---|---|---|---|
| nrf52840dk | 320040 / 12664 | 160437 / 11752 | 156440 / 10224 | **137116 / 10224** | -57.2 % / -19.3 % |
| feather_nrf52840 | 149316 / 7096 | 50717 / 6384 | 46768 / 4856 | **46768 / 4856** | -68.7 % / -31.6 % |
| stm32wb | 254604 / 13908 | 119404 / 12996 | 115392 / 11468 | **96064 / 11464** | -62.3 % / -17.6 % |
| stm32f4 | 66248 / 5024 | 44004 / 5016 | 40068 / 3180 | n/a (no BTstack) | -39.5 % / -36.7 % |
| samd21 | 63436 / 11288 | 51484 / 11280 | 47772 / 9436 | n/a | -24.7 % / -16.4 % (RAM is 8192 B stack + 1.2 KB) |
| pico | 75888 / 3660 | 69196 / 3656 | 65772 / 3608 | n/a | -13.3 % (gate ram ~flat; see 3.1) |
| pico2 | 71128 / 3272 | - | 62760 / 3220 | n/a | -11.8 % |
| pico_w | 185508 / 8036 | 137760 / 8012 | 134288 / 7964 | **118204 / 7964** | -36.3 % |
| pico2_w | 176284 / 7652 | - | - | **115660 / 7580** | -34.4 % |
| smk_kbd_rp2040 | 207192 / 6648 | - | - | **133560 / 6572** | -35.5 % |
| esp32c6 | 687976 / 545876 (21,244 real) | - | - | estimate, see below | est. -65..-90 KB (-10..-13 %) |

Swift-side additions (estimates from symbol sizes, re-measure): String removal -9..-11 KB pico family (5 targets), -8..-9 KB
stm32f4/nrf52840dk/feather/stm32wb (the stm32wb/nrf `printf`-free builds keep nothing else String-ish), -16..-20 KB esp32c6.
samd21: ~0 (excluded). `defaultKeymapBytes` -> InlineArray: -279/-295 B SRAM on pico family and esp32c6, flash neutral.

esp32c6 estimate by item (all via Kconfig, none measured end-to-end because the IDF build is not safely probe-able read-only):
`-Os` -25..-38 KB (12-17 % of ~250 KB of IDF-compiled code; includes IRAM text), assertions silent -8..-12 KB, String removal -16..-20 KB,
NimBLE central/observer/GATT-client off -8..-18 KB (ble_gap central/observer paths, ble_gattc.c 16 KB at -Os), `esp_err_to_name` table -3..-4 KB,
`BT_NIMBLE_PRINT_ERR_NAME` off -0.5..-1.5 KB. DRAM: `.data.rel.ro` to flash -1.26 KB, keymap InlineArray -0.28 KB.

## 5. Design: changes in order (one commit each; gate `--only` the affected targets after each)

Order matters only where noted. Do steps 2-4 first (largest, mechanical, link-time), then Swift, then ESP.

### Step 0 — re-measure
On the then-current tree: `tools/build_all.sh --baseline pre-flashram` (no size check) and keep `build_gate/`. All "before" numbers in the
final summary come from this row, not from `6.4.2-phase4`. If latency/battery changed `Sources/smk/*` or the platform glue files in step 2,
reconcile first.

### Step 1 — hermetic esp32c6 gate (prerequisite for every sdkconfig change; LANDS IN THE LATENCY ITEM, see Integration notes Z1)
`tools/build_all.sh:53`: `idf.py -B "$d" -DIDF_TARGET=esp32c6 -DSDKCONFIG="$PWD/$d/sdkconfig" build`. The build dir is `rm -rf`'d at the top of
`build_one`, so `sdkconfig` regenerates from `sdkconfig.defaults` every gate run. No baseline change expected (defaults == current root sdkconfig,
verified). Verify: gate esp32c6 flash/ram identical to `pre-flashram`. Also delete the stale root `sdkconfig` before any local `idf.py build` after
editing defaults (it is gitignored; a hook warns about editing it directly, which is correct).

### Step 2 — optimise C and keep per-function sections on the four hand-rolled ARM ports
Files: `ports/nrf52840/CMakeLists.txt:80-81`, `ports/stm32f4/CMakeLists.txt:47,53`, `ports/stm32wb/CMakeLists.txt:57,60`, `ports/samd21/CMakeLists.txt:48-49`.
- Add C/ASM-only compile options so Swift's custom step is untouched:
  `add_compile_options("$<$<COMPILE_LANGUAGE:C,ASM>:-Os;-ffunction-sections;-fdata-sections>")` (samd21 already has the sections flags; add `-Os`).
- **Carve-out, required for behaviour neutrality**: the placeholder busy-wait `vTaskDelay` loops are `for (volatile uint32_t i...) nop` whose duration
  *is* the scan tick on these ports (`ports/nrf52840/platform/platform_glue.c:73`, `stm32f4:43`, `stm32wb:50`, `samd21:139`; samd21 also has `dbg_delay`
  `:47` and the LED bit-blink probes). At `-Os` the loop iterates ~2-3x faster than at `-O0`, which would shorten the scan period, debounce window and macro
  tick. Pin them: `set_source_files_properties(platform/platform_glue.c PROPERTIES COMPILE_OPTIONS "-O0")` (source-level options come after directory
  options, so `-O0` wins) on all four. If the latency item has already replaced these loops with a hardware timer, drop the carve-out and say so in the commit.
- Do NOT touch Swift flags.
Verify: gate for the 4 ports + feather; `--check-polls`; compare `build_gate/<t>/symbols.txt` before/after and require that every removed symbol is a
vendored-C function (no `smk`, `kb_`, `init_`, `*_Handler`, `*_IRQHandler`, `app_main_swift`, `posix_memalign`, `_init`, `main`). Expected: Table 4 "flags only" column.
`.text*` input sections are already matched by `*(.text*)` in the stm32/samd21 scripts and by `nrf_common.ld`/`data_rel_ro_flash.ld` (probe linked cleanly);
confirm `KEEP(*(.isr_vector))`/`.init_array` still present in the map.

### Step 3 — RP2040/RP2350 family: `-Os`, nano, smaller pico_printf
File: `ports/rp2040/CMakeLists.txt` (before `include(pico_sdk_import.cmake)`, i.e. before `:25-30`).
- `if(NOT CMAKE_BUILD_TYPE) set(CMAKE_BUILD_TYPE MinSizeRel CACHE STRING "" FORCE)` (pico-sdk honours a preset value; today it defaults to Release `-O3`).
  `MinSizeRel` = `-Os -DNDEBUG`. Keep `-g` out of scope (no effect on size). If `build_rp2040.sh` passes a build type explicitly, change it there.
- `target_link_options(smk_rp2040 PRIVATE --specs=nano.specs)` and `target_compile_options(smk_rp2040 PRIVATE "$<$<COMPILE_LANGUAGE:C,CXX,ASM>:--specs=nano.specs>")`
  (compile too, so C sees the nano `newlib.h`; the Swift ClangImporter keeps the regular include path and never touches `struct _reent`).
- `target_compile_definitions(smk_rp2040 PRIVATE PICO_PRINTF_SUPPORT_FLOAT=0 PICO_PRINTF_SUPPORT_EXPONENTIAL=0)` — `kb_log` only prints `%s`; pico-sdk's
  `panic()` still reaches `vprintf`, so the printf family stays but loses `_etoa` 1404 + `_ftoa` 1192 B (at -O3).
- Swift ClangImporter include lines near `ports/rp2040/CMakeLists.txt:345-420` must not gain `-isystem newlib-nano`; leave as is.
Verify: all five pico targets; pico and pico2 are the hardware-verified canaries (section 7).

### Step 4 — BTstack logs off
Remove `#define ENABLE_LOG_INFO` and `#define ENABLE_LOG_ERROR` from `ports/nrf52840/platform/btstack_config.h:15-16`,
`ports/stm32wb/platform/btstack_config.h:21-22`, `ports/rp2040/platform/btstack_config.h:12-13`. Keep `ENABLE_PRINTF_HEXDUMP` and the
`hci_dump_embedded_stdout.c` source (it `#error`s without the define — found by the probe). Leave a comment: "no hci_dump backend is ever installed".
`HAVE_ASSERT` stays as it is per port (rp2040 only). Verify: `nm -u` over the objects shows no `vsnprintf`/`printf` reaching the link; size row (Table 4 last column).
Benefit is mostly on the BLE targets and only fully realised together with step 2 (function sections) and 3/2 nano.

### Step 5 — remove `String` from the shipped path (all targets except samd21)
Files and exact changes:
1. `Sources/SMKCore/KeymapBinary.swift:129`: `case text([UInt8], msPerChar: Int)`; `:355` replace the `String(decoding:)` closure with
   `Array(bytes.extracting(offset..<offset + length))`-equivalent copy (use the Span API already used on that line; no `String`). Equatable stays
   (array equality).
2. `Sources/SMKCore/MacroPlayer.swift:343` `leafTextBytes = bytes`.
3. `Sources/smk/Main.swift:200` and `:354`: replace `kb_log(x == .wired ? "A" : "B")` with `if x == .wired { kb_log("A") } else { kb_log("B") }`
   (each literal then converts to a constant C string).
4. `Sources/smk/BleHelper.swift:51-56,:334,:344,:357`: replace `kbLogDbg(String)` with `kbLogRc(_ msg: UnsafePointer<CChar>, _ rc: Int32)` calling a second
   fixed-signature `@_extern(c, "printf")` binding (`"[SMK] %s rc=%d\n"`); output text unchanged. Replace `:92-94` with `[UInt8]` literals
   (`[0x53,0x4D,0x4B,...,0]`) or `StaticString`-backed storage — no `.utf8`.
5. `ports/nrf52840/BleHidSdc.swift:145`: `[0x73, 0x64, 0x63, 0]`.
6. Tests: `Tests/SMKCoreTests/MacroPlayerTests.swift:82,100,114,124,426` and `KeymapBinaryTests.swift:212` use `.text("ab", ...)`; add a test-only
   helper `func text(_ s: String, msPerChar: Int) -> MacroStep { .text(Array(s.utf8), msPerChar: msPerChar) }` in `Tests/SMKCoreTests/` and switch the call sites.
New host tests (add to `MacroPlayerTests.swift`/`KeymapBinaryTests.swift`):
- decode a text step whose payload is `[0x61, 0xFF, 0x62]` -> `.text([0x61,0xFF,0x62], ...)` (raw bytes kept) and play it: exactly one keystroke `a`, then
  `.finished()` (aborts at the first unmappable byte, same observable result the old repaired-String path produced);
- the same with valid multi-byte UTF-8 `[0x61, 0xC3, 0xA9]`: types `a`, aborts at `0xC3`;
- empty text step still consumes no tick (existing test must keep passing unchanged);
- `MacroStep` equality across `.repeatBlock` still works.
After: rerun the relocation scan (Appendix B) on every target; the String callers list must be empty (samd21 excepted). Remaining array-growth
specialisations are Step 8.
Heap note: a text step now allocates a `[UInt8]` instead of a (<=15 B inline) `String`; negligible and already the case once `Array(string.utf8)` ran.

### Step 6 — move static Swift data out of RAM
a. `generate_default_keymap.sh:208`: emit `let defaultKeymapBytes: InlineArray<N, UInt8> = [` with N = payload length per `#if` branch (the generator already
   prints "(263 bytes)"); update the two consumers `Sources/smk/Main.swift:48,:120` (they already call `.span`; nothing to change) and the tests: add a test-only
   `var defaultKeymapArray: [UInt8]` (copy from `.span`) and switch `PayloadBuilder.swift:99`, `BoardPayloadRoundTripTests.swift:102`, `KeymapBinaryTests.swift:81,105,278,304`
   (`.count` works on InlineArray; `==` and `+ [0]` need the array). Re-run `./generate_default_keymap.sh` and commit **both** generated files
   (`DefaultKeymapGenerated.swift`, `Tests/SMKCoreTests/BoardPayloadsGenerated.swift`). Effect: -279 B SRAM on pico family and esp32c6; the bytes move to `.rodata`.
b. esp32c6 `main/linker.lf`: add `[sections:swift_relro]` with `.data.rel.ro+` and map it to `flash_rodata` for `libmain.a` (same pattern as the existing
   `swift_metadata`/`swift_default` scheme). Effect: -1,260 B DRAM. Same reasoning as 9ddaafc: static link, no loader, nothing writes it. This is the one change on
   esp32c6 that can fail at boot (a store into flash-mapped rodata faults), hence a hardware check.

### Step 7 — esp32c6 `sdkconfig.defaults` (append; comments explain each)
```
# Size: IDF components at -Os instead of -Og (debuggability of IDF internals is not a product feature).
CONFIG_COMPILER_OPTIMIZATION_SIZE=y
# Assertions still abort(); only the expression/file strings go. (Panic output stays on.)
CONFIG_COMPILER_OPTIMIZATION_ASSERTIONS_SILENT=y
# esp_err_to_name() table. ESP_ERROR_CHECK messages show numeric codes instead of names.
# CONFIG_ESP_ERR_TO_NAME_LOOKUP is not set
# Peripheral-only keyboard: no scanning/central/GATT client (esp_hidh/nimble_hidh are not linked today).
# CONFIG_BT_NIMBLE_ROLE_CENTRAL is not set
# CONFIG_BT_NIMBLE_ROLE_OBSERVER is not set
# CONFIG_BT_NIMBLE_PRINT_ERR_NAME is not set
```
`BT_NIMBLE_GATT_CLIENT` depends on `ROLE_CENTRAL` (Kconfig `bt/host/nimble/Kconfig.in:106-108`) and turns off by itself. Delete the root `sdkconfig` first
(step 1 makes the gate immune). Commit each Kconfig line separately so a build/link/BLE regression bisects to one line. If `esp_hid` fails to compile or link with
central off (nimble_hidh.c is gated only on `CONFIG_BT_NIMBLE_HID_SERVICE`, but it is not linked today), revert that pair and keep the rest; do not patch IDF.
Do NOT touch: any `PM_*`/`ESP_SLEEP_*`/`FREERTOS_*`/`SPI_FLASH_*`/`ESP_PHY_*`/`ESP_TIMER_*` option (the battery item may add light sleep; IRAM placement is required while
BLE is active), NimBLE buffer/MSYS/ACL/EVT counts, `BT_NIMBLE_50_FEATURE_SUPPORT`/2M/coded PHY, `ESP_MAIN_TASK_STACK_SIZE` (comment at the top of `sdkconfig.defaults`),
log levels (see 8).

### Step 8 — optional, only if the numbers after steps 1-7 justify it
- Array-growth specialisations: pico shows 12 `_ContiguousArrayBuffer._consumeAndCreateNew` specialisations, ~6.0 KB on Cortex-M0+ (KeyTransition 804, MacroStep 604,
  LayerEffect 592, KeyAction 520, MacroDefinition 508, [Int] 504, [Bool] 452, [UInt8] 448, [[KeyAction]] 388, ConnectionToggleEvent 384, plus String.Index/[Int8] that
  vanish in step 5). KeyTransition/LayerEffect/ConnectionToggleEvent are built per scan tick with `append`. Replacing them with `reserveCapacity`+fixed buffers saves
  ~2.5 KB M0+/~1 KB M4 but touches the hot path the latency item just reshaped: only do it if latency already restructured those arrays.
- Compile out `kb_log` on targets with no sink (pico family, nrf, stm32f4, stm32wb): ~0.5-0.6 KB each (the ~20 literals in `Main.swift`, `LayerEngine.swift`).
  Needs an `SMK_LOG_SINK` flag defined for esp32c6 and samd21 only. Low value after the big cuts.
- `.swift_modhash` 608 B on pico family (16 B x 38 per-file objects); only if a clean discard in the linker script is found. Not worth a forked pico script.

### Step 9 — record the baseline and point the gate at it
1. `tools/build_all.sh --baseline 6.4.2-flashram --check-polls` (clean tree, all 11 targets, host tests). Appends the row to
   `docs/superpowers/notes/swift64-sizes.md`.
2. `tools/build_all.sh:16` `AGAINST="6.4.2-flashram"` (and the comment above it).
3. Fix doc drift: `CLAUDE.md` still says the gate compares against the `6.4.2-sdk-2026-11-16` row (the script was already on `6.4.2-phase4`); update both the Gate
   paragraph and the "Pinned SDK versions" sentence to name `6.4.2-flashram`, and add the notes-file paragraph (what moved, the nano/-Os decision, the pico `.data` and
   esp32c6 dummy-RAM metric caveats from 3.1).
4. In the gate's per-target log line also print real SRAM (sum of ALLOC sections with VMA in the RAM range) next to the legacy `ram`; keep the legacy figure as the
   gated one so rows stay comparable. (RP2040 family: include `.data`; esp32c6: exclude `.flash_rodata_dummy`.)
5. Confirm a no-op gate re-run passes the +2 % check against the new row.

## 6. Verification summary (build time)
- Per step: `tools/build_all.sh --label <step> --only <targets>`; all 11 targets + host tests at steps 5, 6, 9; `--check-polls` at 2, 3, 5, 9.
- `tools/poll_functions.txt`: **no edits expected.** Entries are Swift (`KeyMatrix.scan`, `smkSettleDelay`, `smk_clock_init`, `uartPutChar`/`uartDebugInit` with a
  private-discriminator hash) or ROM/SDK callees (`esp_rom_delay_us`, `busy_wait_us_32`). Step 5 changes `MacroStep` and `kb_log` call sites only, not these names.
  samd21 `UartDebug.swift` is deliberately untouched so `uartPutChar`'s mangled name (which embeds a file-derived hash) stays valid. If any name does change,
  re-derive it with `nm` and edit the line (note the mangler substitutions in CLAUDE.md).
- Host tests: step 5 tests above; step 6 keeps `builderMatchesShellGenerator`, `compiledDefaultKeymapRoundTrips`, `hostBuildFallsBackToTheSmkKbdBoard` green via the test helper.
- After step 5, relocation scan (Appendix B) per target and `nm --size-sort` show no `$eSS`/`validateUTF8`/`repairUTF8`/`utf8CString` references from app code.
- After steps 2-4: `nm -u` on all vendor objects shows no `printf`/`vsnprintf`/`_vfprintf_r` in the link of nrf/stm32wb; the 28 KB `_vfprintf_r` family is gone.
- ESP: after step 7 read `build_gate/esp32c6/sdkconfig` to confirm each option landed (they are not silently overridden by a stale root file).

## 7. Hardware checks for the user
esp32c6 smk_kbd (hardware-verified BLE board; every change here is exercised on it):
1. Boots cleanly from flash after step 6b (`.data.rel.ro` in flash-mapped rodata); no panic/reset loop in the first seconds. Highest-risk single change.
2. BLE advertises, pairs and reconnects with iPhone and Mac with the existing bond (NVS bond data survives); types normally; no change in connect/reconnect time.
3. Configurator keymap upload + readback, factory reset, macro playback including a text step (ASCII), battery % still updates (the BLE logging/String change touched `BleHelper.swift`).
4. Force an error path (e.g. adv failure message) is not practical; instead confirm the monitor still prints the `[SMK]` lines and that a deliberate `abort()` path still reboots.
pico and pico2 (hardware-verified enumeration):
5. Enumerates as "SMK Keyboard" with both HID interfaces after `-Os`/nano; keys register on a wired matrix if one is available; keymap upload works (flash write critical section is the `-Os` canary).
Boards marked build-only (nrf52840dk, stm32f4, stm32wb, samd21, pico_w, pico2_w) have no hardware result to regress, but the `-O0 -> -Os` and function-section changes are the first time that
C ever runs optimised:
6. feather/nice!nano (nrf52840): after reflash, USB still enumerates (it did not before for unrelated reasons, see CLAUDE.md); scan period unchanged (the `-O0` platform_glue carve-out).
7. smk_kbd_rp2040 / any CYW43439 board when it exists: BLE advertise + pair (BTstack logs removed, `-Os`).
8. When any STM32F4/WB or SAMD21 board is on the bench: USB enumeration and a key press; STM32WB CPU2 BLE bring-up (ST IPCC code is now optimised, strict aliasing on).

## 8. Decisions and rejected alternatives
- **`-Os` + `-ffunction-sections` for C on the hand-rolled ports (accepted).** `-O0` was never a decision, it is the CMake default. Cost: first-time optimised C
  (strict-aliasing, timing). Mitigation: `-O0` only for `platform_glue.c`; hardware list above. Rejected `-Oz`/LTO: marginal over `-Os`, LTO interacts badly with
  the SDKs' weak symbols and the Swift object.
- **newlib-nano (accepted for all ARM targets).** Measured -2 KB..-4 KB flash (M4 builds without printf), RAM -1.84 KB (stm32f4 5024 -> 3180). `--specs=nano.specs` on
  both compile and link. Risks: no `%f`/`%lld` in newlib printf (nothing uses it after step 4; pico uses pico_printf; samd21's UART probe prints hex by hand), nano malloc is first-fit
  without bins (heap behaviour for Swift arrays is allocate-small/free; hardware heap-exhaustion not testable here). Rejected: replacing newlib with picolibc (large port change),
  or a custom allocator behind `posix_memalign` (saves another ~2 KB flash / ~1 KB RAM, but replaces tested allocator code with new code and needs a hardware heap test).
- **BTstack logs off (accepted).** Provably dead (no `hci_dump_init`). If someone later wants BTstack tracing, they re-add the two defines and `hci_dump_init(hci_dump_embedded_stdout_get_instance())`
  in the port's BLE bring-up; note this in the config comment.
- **`MacroStep.text` as bytes (accepted)** over keeping `String` and a `-Xfrontend` stdlib trim: the editor produces ASCII only (`AsciiKeycodes.swift` is the contract),
  the player already treats bytes, and `String` cannot be removed any other way. Rejected `StaticString`/offset-into-payload (the decoded payload is not retained).
- **`defaultKeymapBytes` as `InlineArray` (accepted)** over forking pico-sdk's linker scripts for `.data.rel.ro` (RP2040 + RP2350 copies of `memmap_default.ld`, ~0.8 KB SRAM and
  flash, continuous merge burden on SDK bumps). Revisit only if pico SRAM becomes a constraint.
- **IDF `-Os` (accepted).** Not `PERF`/`DEBUG`. IRAM text shrinks too. Not changing the BLE controller blob (precompiled).
- **Assertions silent (accepted)**, not DISABLE: failures still abort and reboot; only the message is lost.
- **NimBLE central/observer off (accepted, conditional).** Needs `esp_hid` to keep building; revert the pair if not. Not touching PHY/ext-adv/buffer counts: BLE behaviour and throughput.
- **Log level to WARN (rejected by default).** Would drop ~5 KB of `I (` strings and the boot banner the user reads on the monitor; a user decision, not a neutral change. If wanted:
  `CONFIG_LOG_MAXIMUM_LEVEL_WARN=y` (and `BT_NIMBLE_LOG_LEVEL_WARNING`), measure separately.
- **Panic output silent / `PICO_PANIC_FUNCTION=` empty (rejected).** Saves printf on pico but removes the only crash evidence (the BLE bring-up bugs were found from Guru Meditation output).
- **Smaller stacks/heaps, `BT_NIMBLE_MSYS_*`, ACL/EVT counts, `ATT_MAX_PREP_ENTRIES`, HID instances/reports (rejected).** Real RAM wins on esp32c6 (heap, not in the gate), but they change BLE robustness and cannot be
  sized without a heap/stack high-water measurement on hardware. Recommend a separate debug-only "paint stack, log high-water" feature, then revisit. samd21's 8,192 B stack is 87 % of its gated RAM; same reason.
- **Dropping vendor flash-chip drivers / `SPI_FLASH_VENDOR_*` (rejected):** unknown flash parts on real boards.
- **TinyUSB feature trimming (rejected):** already `CFG_TUD_HID 2`, everything else 0, `CFG_TUSB_DEBUG 0`.
- **Gate metric change (rejected):** history in `swift64-sizes.md` stays comparable; the real-SRAM column is informational.

## 9. Risks
1. Optimised first run of vendored C on four ports with no hardware to catch an aliasing/timing/ISR-ordering regression. Mitigated by the platform_glue `-O0` carve-out, symbol-diff gate, and hardware list; the two
   hardware-verified RP2040 boards and the esp32c6 board cover the other half.
2. `-ffunction-sections` + `--gc-sections` could drop a function only referenced through a weak alias or a linker-script `KEEP` omission. The symbol-diff rule in Step 2 and a boot/enumeration check cover it; the probe links
   cleanly on all ports.
3. esp32c6 `.data.rel.ro` in flash: boot-time fault if anything writes it. Same reasoning as 9ddaafc, but unproven on this chip until step 6b is flashed.
4. NimBLE role trimming could expose a compile/link dependency in `esp_hid` or a feature iOS/macOS expects (GATT client use by the host is irrelevant for a peripheral, but verify bonding/reconnect).
5. Nano printf drops float: any future `kb_log`/BTstack log with `%f` silently prints nothing. None exist (verified by the `%` string scan).
6. The numbers for String removal (ARM) and esp32c6 (all items) are estimates until built; the final row may land at the low end. The ranking does not depend on them.
7. Latency/battery items may alter the same files (Main.swift, MacroPlayer, platform_glue.c, sdkconfig.defaults, GPIORegisters). Re-read before editing; the carve-out in step 2 exists because of the placeholder loops.
8. `PICO_PRINTF_SUPPORT_FLOAT=0` must be applied to the target that compiles `printf.c` (it is part of `smk_rp2040` through the INTERFACE library); verify `_etoa`/`_ftoa` vanish with `nm`.

## Appendix A — measurement method (how every number above was produced)
All commands run from the repo root against an existing `build_gate/<t>/`; nothing in `build_gate/` is modified. ARM tools: `/opt/homebrew/opt/arm-gcc-bin@14/bin` first in `PATH`
(`ninja -t commands` emits bare `arm-none-eabi-gcc`; Homebrew's gcc 16 would otherwise be picked and fail on `stdint.h`).
1. `ninja -t commands <ninja_target> -C build_gate/<t>` gives every compile line and the link line (the RP2040 link line is chained with `&& objcopy && picotool`; split on ` && ` and take the segment whose
   first token ends in `gcc`/`g++` and which has `-o *.elf`).
2. For each C/ASM compile line: drop `-MD/-MF/-MT`, replace `-o`, optionally strip any `-O?` and append `-Os -ffunction-sections -fdata-sections` and `-I<scratch>` (for a modified
   `btstack_config.h`, copy it to `<scratch>/` with the two `ENABLE_LOG_*` lines removed and put `-I<scratch>` first). Compile into `<scratch>/obj_<t>_<variant>/` (cwd = the build dir).
3. Relink: the original link line with each object path swapped for its scratch twin, `-o <scratch>/<t>_<variant>.elf`, and `--specs=nano.specs` inserted after the compiler for the nano variants. The Swift object
   (`smk_swift.o`, or the per-file `*.swift.o` on RP2040) is reused unchanged.
4. `arm-none-eabi-size -B` -> flash = text+data, ram = data+bss (the gate's own formula). The `base` variant must reproduce the gate row exactly (it did for all eleven).
Reference implementation: `/private/tmp/claude-501/-Users-maxburger-esp-smk/1d3dc38a-d46e-42eb-9b86-5dfe9e8db447/scratchpad/probe-size/full.py` (scratch, may be cleaned up; the four steps above are enough to rewrite it in ~40 lines).
For esp32c6 use `compile_commands.json` (`-Og` -> `-Os` per object) for per-file deltas; archive totals come from `my_swift_keyboard.map` (note `.rodata.*.str1.4` merged strings are attributed to the first object that contains them,
e.g. a 50 KB bucket under `stdio_vfs.c.obj` is *all* merged log strings, not stdio).

## Appendix B — String-caller scan (use after step 5, every target)
`arm-none-eabi-objdump -dr <swift .o> | awk` over relocations: report any function whose name matches `smk|app_main` that calls a symbol matching
`\$eSS|_StringGuts|validateUTF8|repairUTF8|utf8CString|UTF8View|_StringObject`. On RISC-V use `riscv32-esp-elf-objdump` and `R_RISCV_CALL|R_RISCV_JAL`; per-file objects on RP2040 are under
`build_gate/<t>/CMakeFiles/*/**/*.swift.o`, a single `smk_swift.o` elsewhere. Expected after step 5: empty (samd21: only `UartDebug`/`smk_debug_probe`).

## 10. Integration notes (reviewed against the latency and battery designs)

Reviewer edits; these supersede earlier text where they differ. Landing order is latency, battery, size.

Z1. Step 1 (hermetic gate, `-DSDKCONFIG`) moves into the latency item, whose `CONFIG_FREERTOS_HZ` edit is otherwise inert in the gate. When size starts, Step 0 re-measures against the last row recorded by battery (`6.4.2-battery`, esp32c6-only change) and `pre-flashram` is recorded from the same tree. Gate comparisons by the earlier items use their own new rows, never `6.4.2-phase4`.

Z2. Hard rule: every esp32c6 change that needs hardware to prove safe on smk_kbd is opt-in, default off. That covers Step 6b (`.data.rel.ro` in flash can fault at boot) and all of Step 7 (`-Os` for IDF, silent assertions, no err-name table, NimBLE central/observer off), none of which can be verified without the board. Shape: Step 7's lines go into a tracked overlay `tools/sdkconfig.size` (not `sdkconfig.defaults`), built as `SDKCONFIG_DEFAULTS="sdkconfig.defaults;tools/sdkconfig.size"`; Step 6b is a Kconfig `SMK_RELRO_IN_FLASH` (default n) used in `main/linker.lf` through its `if SMK_RELRO_IN_FLASH = y:` conditional, and also listed in the overlay. The gate's esp32c6 row therefore stays the default build; the builder additionally records the overlay build as an informational row `6.4.2-flashram-esp-size` in `swift64-sizes.md` with the real-DRAM figure, and the est. -65..-90 KB is realised when the user flips the overlay after the hardware list in section 7 (items 1-4) passes. Changes that are compile- or host-test-provable stay default-on: Steps 2-4 (ARM only, none is smk_kbd), Step 5 (String removal: behaviour-neutral, host-tested, but it does touch `BleHelper.swift`, hence hardware check 3) and Step 6a (InlineArray keymap bytes, `.rodata`).

Z3. Step 2 carve-out shrinks. The latency item deletes the `vTaskDelay` busy loops on nrf52840/stm32f4/stm32wb/samd21 (`smk_platform_poll` plus a real clock), so after it lands the `-O0` pin on `platform_glue.c` is only needed for what loops are left: grep `volatile` in each `platform_glue.c`; samd21 keeps `dbg_delay` and the LED bit-blink probes, so pin that port's file (or those functions) and drop the pin elsewhere. The new SysTick/`smk_now_us` retry loop is Swift, not affected. The `--check-polls` entries added by the latency item (`smk_scan_idle`, `smk_now_us`) must still pass after Step 2/5; if inlining at `-Os` merges `ScanPacer` differently, re-derive from `nm`, never delete an entry.

Z4. Step 5 re-scan. Line numbers cited in Step 5 (`Main.swift:200`, `:354`, `BleHelper.swift:51-56`, `:334`, `:344`, `:357`, `:92-94`) will have moved after the latency and battery items. Locate by content. Those items add new `kb_log` calls and a BLE connection log line, the builder must confirm none uses `String`, interpolation or a ternary of literals (Appendix B relocation scan run on every target, after Step 5, must be empty; fix new offenders rather than waiting for the scan to fail).

Z5. Step 8 (`kb_log` compile-out) must keep the sink whenever `SMK_LATENCY_TRACE` or a battery log is built: define `SMK_LOG_SINK` for those cases too. The latency trace needs `printf` through `kb_log`; "log levels" in Step 7 are IDF levels and do not affect it (kb_log is plain printf).

Z6. Step 3 and Step 4 touch `ports/rp2040/CMakeLists.txt`, which the latency item also edits (`ScanIdle.swift`, `SMK_LATENCY_TRACE` option). Rebase, do not overwrite. Step 4 note stays: removing `ENABLE_LOG_*` from the three `btstack_config.h` must not disturb `ports/common/BleHidGatt.swift`'s event handling (it uses event packets, not log output).

Z7. CLAUDE.md edits this item owes: fix the Gate paragraph and "Pinned SDK versions" sentence (still `6.4.2-sdk-2026-11-16`), document `-Os`/function sections/nano on the ARM ports, the BTstack logs-off note and how to re-enable, the esp32c6 size overlay and `SMK_RELRO_IN_FLASH`, the pico `.data` and esp32c6 dummy-RAM metric caveats, and the `String`-free rule for new shipped-path code.

Z8. Checked against the code: `tools/build_all.sh:16` AGAINST and `:53` unhermetic call; CLAUDE.md gate text really is stale; `Main.swift:200` and `:354` are the two ternary `kb_log` calls; `KeymapBinary.swift:129` is `case text(String, ...)`; `generate_default_keymap.sh` emits the keymap array (the `:208` citation was not re-checked). The size numbers are the designer's measurements and were not reproduced here.
