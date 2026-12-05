# Key latency: 1 ms scan clock, eager-press debounce, short BLE interval

Status: design, not implemented. Branch base: `swift-6.4-adoption` @ 4142160. Written for a builder who has not
read the investigation; every claim marked "verified" was read in the file cited, every number marked "estimate" was
derived, not measured (nobody has hardware access during this run).

## 1. Intent

Press-to-report on ESP32-C6 is about 50 ms. Two things make it so, and both are in the shared scan loop
(`Sources/smk/Main.swift:297-381`):

1. The loop sleeps `vTaskDelay(1)` (Main.swift:380). `CONFIG_FREERTOS_HZ=100` (root `sdkconfig:2966`; nothing in
   `sdkconfig.defaults` sets it), so one iteration is 10 ms.
2. `DebouncedMatrix` (`Sources/SMKCore/Debounce.swift:3-27`) needs 5 agreeing samples in both directions, and the
   first sample only starts the count. A press is reported on the 5th sample, which is 4 iterations after the first
   one. That is 40 ms plus up to 10 ms until the first sample. Average about 45 ms, worst about 50 ms.

The goal is at most 5 ms from the first raw contact to the report leaving the firmware, on every target, and a BLE
connection interval that does not add tens of ms on top.

The investigation found that "one loop iteration" means something different on every target (section 3), and that
several wall-clock behaviours (macro timing, factory-reset hold, battery poll) are tied to that unit. So the work
is a real scan clock first, and the debounce change second.

## 2. Goals and non-goals

Goals
- A 1 ms scan period on all 11 gate targets, driven by a real microsecond/millisecond clock, not a tick count or
  an uncalibrated loop.
- Eager press debounce with chatter rejection kept; host-tested in SMKCore.
- Every tick-count assumption converted to milliseconds (macros, battery poll, reset hold) with unchanged
  wall-clock behaviour as the intent.
- BLE connection parameters requested at 7.5-15 ms with peripheral latency (NimBLE and BTstack).
- USB keyboard endpoint `bInterval` 5 -> 1.
- A compile-time latency trace, zero cost when off.
- No report is ever lost because a transport was busy (section 5.9). This is a prerequisite: at 1 ms cadence it
  becomes reachable.

Non-goals
- Light sleep / tickless idle, WFI between scans. Power is addressed only by BLE peripheral latency. (Section 11
  lists WFI as a follow-up.)
- Changing the vendor/raw HID (keymap upload) endpoint interval (stays 5 ms; upload speed is not the topic).
- Real `kb_log` sinks on nRF52840 / STM32F4 / STM32WB (they are no-op stubs today; see 5.10).
- Matrix electrical changes (settle delay stays 5 us).
- Changing the keymap payload format or the upload protocol.

## 3. Per-target facts (verified)

What one loop iteration costs today, and what the platform provides.

| Target | Today's pacing | One iteration | Real clock available |
|---|---|---|---|
| esp32c6 | FreeRTOS `vTaskDelay(1)`, `CONFIG_FREERTOS_HZ=100` (sdkconfig:2966) | 10 ms exactly | `esp_timer_get_time()` (symbol present in the esp32c6 gate ELF); `esp_rom_delay_us` already used by the settle delay (`Sources/smk/GPIORegisters.swift:65`) |
| pico, pico_w, pico2, pico2_w, smk_kbd_rp2040 | `vTaskDelay` is a Swift `@c` shim: `kb_usb_task()`, `ble_kbd_uart_poll()` (kbd board), then `sleep_ms(1)` (`ports/rp2040/PlatformConfig.swift:45-52`) | about 1.1 ms (1 ms plus scan). Already about 10x faster than ESP32 | `time_us_64()` is a real out-of-line function (`hardware/timer.h:242`); `busy_wait_us_32` already used |
| nrf52840dk, feather | C shim `vTaskDelay` (`ports/nrf52840/platform/platform_glue.c:67-76`): pumps USB, MPSL, SDC, BTstack, then `for i < ticks*100000 { nop }` on a `volatile` counter | uncalibrated. Estimate 8-12 ms (about 6-9 cycles per loop pass at 64 MHz) | none. `hal_time_ms()` (`ports/nrf52840/platform/ble_hid_sdc.c:55`) and `tusb_time_millis_api()` (`ports/nrf52840/UsbHid.swift:107-111`) are per-call counters, not time |
| stm32f4 | C shim, same shape, `100000` loops (`ports/stm32f4/platform/platform_glue.c:30-37`) | estimate 6-8 ms at 96 MHz | none (`tusb_time_millis_api` fake counter, `ports/stm32f4/UsbHid.swift:97-103`) |
| stm32wb | C shim, `100000` loops, plus `smk_ble_poll()` (`ports/stm32wb/platform/platform_glue.c:44-52`) | estimate 20-25 ms at 32 MHz | already has a real 1 ms SysTick, but only inside `init_ble_hid()`: `SysTick_Config(SystemCoreClock/1000)` at `ports/stm32wb/platform/ble_hid_wb.c:667` and `SysTick_Handler` at :221 |
| samd21 | C shim, `30000` loops (`ports/samd21/platform/platform_glue.c:136-143`) | estimate 4-5 ms at 48 MHz | none (fake `tusb_time_millis_api`, `ports/samd21/UsbHid.swift:163-169`) |

The loop-pass cycle counts are estimates: the gate ELFs for the ARM ports were not on disk during this
investigation, so `objdump -d --disassemble=vTaskDelay` could not be run. They are not worth measuring, since the
loops are deleted by this design, but they explain why "press-to-report" on ARM was never meaningful: wb is about
100 ms by this arithmetic.

CPU clocks (verified, already in each port's settle code): nRF 64 MHz (`ports/nrf52840/GPIORegisters.swift:81`),
F4 96 MHz (`ports/stm32f4/GPIORegisters.swift:74`), WB 32 MHz (`ports/stm32wb/GPIORegisters.swift:87`),
SAMD21 48 MHz (`ports/samd21/GPIORegisters.swift:98`).

Cost of the work inside one iteration (estimate): 12 strobes x (5 us settle + a few GPIO accesses) is about 80-100 us on
smk_kbd, plus debounce over 60 keys and `processKeyEvents`. Comfortably under 300 us on every target, so a 1 ms
period leaves at least 70% idle. The exceptions are in section 9 (RGB refresh, battery ADC read, flash erase).

Everything that assumes the 10 ms tick (grep result, complete):
- `macroTicks(forMs:)` = `(ms+9)/10` (`Sources/SMKCore/MacroPlayer.swift:13`), used at :329, :333, :492.
- `batteryPollIntervalScans = 2000` (Main.swift:286), ESP32 only.
- `resetHoldScans = 100` (Main.swift:206), all targets. On RP2040 this is 0.1 s today, not the intended 1 s.
- Comments only: Main.swift:204-205, :282-285, `Sources/smk/LedStripDriverRMT.swift:319-322`, `KeyMatrix.swift:42`.
- `rmt_tx_wait_all_done(ledChan, 100)` takes milliseconds directly (LedStripDriverRMT.swift:330); no change.
- Nothing else. `vTaskDelay` is called only from Main.swift (lines 218, 380).

Transport facts (verified):
- `send_wired_report` on every TinyUSB port is `guard tud_hid_n_ready(0) else { return }` (e.g.
  `ports/rp2040/UsbHid.swift:58-61`). If the IN endpoint is busy the report is silently dropped, and Main.swift:371-375
  then records it as sent (`lastSentReport = report`). Today this is nearly unreachable (changes every >=10 ms against a
  5 ms poll). At 1 ms cadence with `bInterval=1` it is reachable. Must be fixed (5.9).
- BTstack `send_keyboard_report` keeps one `pendingReport` and a dirty flag (`ports/common/BleHidGatt.swift:282-290`,
  `:184-188`). Two reports inside one connection interval collapse into the later one, so a short press can vanish.
  With a 10 ms macro hold and a 15 ms interval this is plausible. Needs a small FIFO (5.9).
- NimBLE: `esp_hidd_dev_input_set` queues natively, return value ignored (BleHelper.swift:164-175).
- `usb_descriptors.c:99-100`: keyboard `bInterval` is 5, raw HID `bInterval` is 5.
- `esp_hidd` keeps the NimBLE GAP callback private (`esp_hid/src/nimble_hidd.c:480-516`): `ESP_HIDD_CONNECT_EVENT`
  carries no connection handle, so connection parameters must be requested from a separate GAP listener
  (`ble_gap_event_listener_register`, `ble_gap.h:3954`).
- BTstack delivers `HCI_EVENT_META_GAP` (0xE7) with subevent `GAP_SUBEVENT_LE_CONNECTION_COMPLETE` (0x08), handle at
  bytes 4-5 (`~/btstack/src/btstack_defines.h:2141,2270`, `btstack_event.h:7842`), and `gap_request_connection_parameter_update`
  (`gap.h:1002`).
- `kb_log` is a real sink only on ESP32-C6 (printf) and RP2040 family (`pico_enable_stdio_usb`,
  `ports/rp2040/CMakeLists.txt:204`). It is an empty function on nRF52840, STM32F4, STM32WB, and UART-only on SAMD21.

## 4. Decisions, with rejected alternatives

D1. Scan period: 1000 us on all ARM targets, and on ESP32-C6 only when `CONFIG_SMK_FAST_SCAN=y` (default n, see Integration notes I1; ESP32-C6 smk_kbd keeps the 10 ms period and symmetric 5-sample debounce by default). Defined once as `smkScanPeriodUs` in SMKCore.
- Rejected 2 ms or 5 ms: 5 ms already blows the budget; 2 ms with 2-sample press gives ~3 ms avg, 4 ms worst, which
  meets the target but leaves no margin for the BLE/USB stage and costs nothing to avoid at 1 ms.
- Rejected interrupt-driven scan (GPIO wake on key): needs a full matrix redesign for sleep; out of scope.

D2. ESP32-C6: `CONFIG_FREERTOS_HZ=1000` and pace with `xTaskDelayUntil` (drift-free, aligned to ticks).
- Rejected: keep HZ=100 and pace with an `esp_timer` periodic callback posting a task notification. Works, but adds a
  second scheduling path and the callback runs in the esp_timer task whose priority/latency we do not control.
- Rejected: busy-wait the remainder with `esp_rom_delay_us`. Burns 100% of the CPU on a battery board (smk_kbd);
  starves the idle task.
- Side effects of HZ=1000, checked: tick ISR cost is about 0.3% of a 160 MHz core; `CONFIG_PM_ENABLE` is off
  (`sdkconfig:2489`) and tickless idle is not enabled, so there is no sleep to lose; NimBLE's `npl` callouts convert
  ms to ticks through `HZ` and just get finer; `FREERTOS_IDLE_TIME_BEFORE_SLEEP` default is irrelevant without tickless
  idle; `rmt_tx_wait_all_done` takes ms (no change); `esp_timer` is independent of the tick. Only the comments in
  LedStripDriverRMT.swift:319-322 go stale ("at HZ=100"). Update the comment.
- Trap: `sdkconfig.defaults` only applies when a symbol is absent from `sdkconfig`. The root `sdkconfig` is
  git-ignored and already holds `CONFIG_FREERTOS_HZ=100`, and `tools/build_all.sh:53` runs `idf.py -B build_gate/esp32c6`
  which still reads the root `sdkconfig`. The builder must delete `sdkconfig` and `sdkconfig.old` once (they regenerate)
  and confirm `grep FREERTOS_HZ sdkconfig` says 1000. To make a stale config loud instead of silent, the firmware
  derives its delay in ticks from the real `CONFIG_FREERTOS_HZ` (`max(1, HZ * period / 1_000_000)`). A
  `SMK_FAST_SCAN` build with HZ != 1000 is a build error (`main/CMakeLists.txt`): at HZ=100 the delay clamps to
  10 ms while every constant derived from `smkScanPeriodUs` assumes 1 ms, so a degraded scan is not safe.

D3. ARM ports: one shared Swift pacer (`ports/common/ScanIdle.swift`) over a real clock; cooperative `poll` function
stays per port.
- Clock: `time_us_64()` on RP2040; a SysTick-based clock (1 ms interrupt plus the down-counter for the sub-ms part) on the four
  other ports, in one shared file. Rejected: DWT `CYCCNT` (not on Cortex-M0+ SAMD21; wraps at 44 s at 96 MHz, so
  a `/MHz` microsecond value is discontinuous at wrap). Rejected: per-port hardware timers (TIM2 on STM, TIMER on nRF,
  TC on SAMD21): four implementations of the same thing and peripheral-ownership questions (MPSL owns RTC0/TIMER0 on nRF).
  SysTick is architecturally identical on all four, and WB already uses it.
- Rejected: leave the busy loops and "calibrate" them. A loop count cannot survive wait states, MPSL/USB interrupt load
  or a clock change.
- The pacer busy-waits (spins) for the rest of the period. Power on the ARM ports is not a goal (USB-powered, no
  battery board among them); WFI is a follow-up (section 11).

D4. Debounce: per-key state machine with eager press (default 2 samples), 5-sample release, and a 5-sample per-key
lockout after any stable transition.
- Why 2 and not 1: CLAUDE.md says the settle delay fix (5 us) removed likely ghost presses but is not hardware
  verified. A ghost is a single-sample event, so 1-sample eager press would report it. A second agreeing sample costs
  exactly one period (1 ms) and keeps single-sample rejection. `pressSamples` is a constant; dropping it to 1 is the
  one-line follow-up once Hardware check H4 shows no spurious keys.
- Lockout, not just release counting: after a press is reported, contact bounce re-opens the contact for up to a few
  ms. Ignoring raw state for 5 ms after the transition absorbs that. The same lockout after a release absorbs
  release bounce, which would otherwise look like a fresh eager press. A press seen during lockout is deferred, not
  lost: when the lockout ends, a still-pressed key counts normally.
- Release stays at 5 consecutive samples (about 5 ms): releases are not latency-critical and this is where chatter
  immunity matters (a bounce that returns to the stable state resets the count, as today).
- Rejected: pure time-based per-key timers (QMK style, ms timestamps per key). Needs a clock inside SMKCore's debouncer
  and 4 bytes per key; sample counts at a fixed period are equivalent and trivially testable.
- Rejected: keep symmetric 5 and just run faster. 5 ms of pure debounce is on the budget line by itself.
- The old behaviour stays available as `DebouncePolicy.symmetric(samples: 5)` and remains the default of
  `init(totalKeys:)`, so every existing test passes unchanged.

D5. Macros keep their wall-clock semantics by making the player's tick length a parameter, not by changing its tests:
`MacroPlayer(tickMs: Int = 10)`. Main passes the real scan period (1 ms). Rounding is still up. The minimum hold of a
keystroke or text character stays 10 ms in wall-clock terms (today it is `max(1, ceil(ms/10))` ticks = 10 ms minimum), so a
`holdMs` of 1 does not become a 1 ms press that a 7.5-15 ms BLE interval or a polling host could miss.
Rounding of holds to multiples of 10 ms goes away (a 15 ms hold is now 15 ms, was 20). This is the only intentional
wall-clock change, and it is closer to what the author wrote.

D6. BLE (ESP32-C6: only when `CONFIG_SMK_BLE_FAST_CONN_PARAMS=y`, default n, see I1): request 7.5-15 ms, latency 4, supervision timeout 5 s, after the connection is up, from the peripheral side.
- The constants live once in SMKCore: `smkBleConnItvlMin = 6`, `smkBleConnItvlMax = 12` (1.25 ms units),
  `smkBleConnLatency = 4`, `smkBleSupervisionTimeout = 500` (10 ms units). Check: timeout 5 s > 2 x (1+4) x 15 ms.
- Latency 4 and not larger: peripheral latency lets the radio skip up to 4 empty events, so idle wake rate is
  1/(15 ms x 5) = 1 per 75 ms. A controller that fails to wake for freshly queued data would add at most 75 ms to the
  first key after idle, never more; most controllers wake for pending data and add nothing. Raising it is
  Hardware check H6's follow-up. Latency 0 would double idle radio duty for no latency gain, which is the "idle power
  explodes" case the item warns about.
- Apple accessory guidelines want interval min >= 15 ms; an iPhone may ignore a 7.5 ms minimum and keep its own choice.
  That is accepted: macOS/Windows/Linux/Android take it, and the log line (5.5) shows what each host actually
  granted. Rejected for now: asking 15-30 ms for everyone (iOS-optimal, but forfeits up to 15 ms elsewhere).
- Rejected: the PPCP characteristic alone (hosts treat it as a hint, many ignore it). Cheap to add later.

D7. USB keyboard `bInterval` 5 -> 1 in `ports/common/usb_descriptors.c:100` (full-speed, 1 ms frame). Average
host-side wait drops from about 2.5 ms to about 0.5 ms. The raw HID interface stays 5. The CH9350 wired bridge on ESP32-C6
is a UART path (`WiredHidUart.swift`), unaffected.

D8. `HIDTransport.send` returns `Bool` (accepted). The loop commits `lastSentReport` only on `true`. See 5.9.

## 5. Changes, file by file

### 5.1 SMKCore (compiled everywhere; each new file must be added to ALL SIX lists: `main/CMakeLists.txt`,
`ports/{rp2040,nrf52840,samd21,stm32f4,stm32wb}/CMakeLists.txt`; `Package.swift` globs)

New `Sources/SMKCore/ScanTiming.swift`
```swift
let smkScanPeriodUs: UInt32 = 1000
let smkScanPeriodMs: Int = 1                       // = smkScanPeriodUs / 1000
/// Whole scans in `ms` milliseconds, rounded up, at least 1.
func smkScans(forMs ms: Int) -> Int { max(1, (ms * 1000 + Int(smkScanPeriodUs) - 1) / Int(smkScanPeriodUs)) }

let smkFactoryResetHoldMs = 1000
let smkBatteryPollIntervalMs = 20_000
let smkMacroMinHoldMs = 10

// BLE connection parameters (D6). Units: interval 1.25 ms, timeout 10 ms.
let smkBleConnItvlMin: UInt16 = 6
let smkBleConnItvlMax: UInt16 = 12
let smkBleConnLatency: UInt16 = 4
let smkBleSupervisionTimeout: UInt16 = 500

struct ScanPacer {
    let periodUs: UInt32
    private var nextStart: UInt32
    init(periodUs: UInt32, now: UInt32) { ... nextStart = now &+ periodUs }
    /// Microseconds still to wait before the next scan may start; 0 = start now.
    /// All arithmetic is wrap-safe (`Int32(bitPattern: nextStart &- now)`).
    /// Late by less than half a period: keep the rate (nextStart += period).
    /// Late by half a period or more: resync (nextStart = now + period). Never run a catch-up burst:
    /// back-to-back scans would shorten the debounce lockout in wall-clock terms.
    mutating func remainingUs(now: UInt32) -> UInt32
}
```
New `Sources/SMKCore/ReportQueue.swift`: `struct ReportQueue` of 8-byte reports, capacity 8, in `InlineArray`. `push(modifier:keys:)`;
`pop() -> (modifier, keys)?`; `isEmpty`. On full, drop the OLDEST entry but never a release-to-empty report if it
is the newest (keep newest always, so the final state of the keyboard is always delivered). Used by 5.8.

New `Sources/SMKCore/LatencyTrace.swift` (section 6). Compiled unconditionally (pure, small, `-function-sections` lets the
linker drop it when unused); only its use in Main.swift is under `#if SMK_LATENCY_TRACE`.

`Sources/SMKCore/Debounce.swift` (rewrite, API additive):
```swift
struct DebouncePolicy { var pressSamples: UInt8; var releaseSamples: UInt8; var lockoutSamples: UInt8
    static func symmetric(samples: UInt8 = 5) -> DebouncePolicy { .init(pressSamples: samples, releaseSamples: samples, lockoutSamples: 0) }
    static let eager = DebouncePolicy(pressSamples: 2, releaseSamples: 5, lockoutSamples: 5) }  // sample counts at smkScanPeriodUs
struct DebouncedMatrix { init(totalKeys: Int, policy: DebouncePolicy = .symmetric()) ... }
```
Per key and update (replaces the loop body):
```
if lockout[i] > 0 { lockout[i] -= 1; counters[i] = 0; continue }      // raw ignored
if raw[i] != stable[i] {
    counters[i] += 1
    if counters[i] >= (stable[i] ? releaseSamples : pressSamples) {
        stable[i] = raw[i]; counters[i] = 0; lockout[i] = lockoutSamples }
} else { counters[i] = 0 }
```
State grows by one `InlineArray<256, UInt8>` (256 B RAM). With `.symmetric()` the output is bit-identical to today's
(lockout 0 never enters the first branch), which is what the unchanged tests pin. `pressSamples >= 1` assumed.

`Sources/SMKCore/MacroPlayer.swift`
- `func macroTicks(forMs ms: Int, tickMs: Int = 10) -> Int { (max(0, ms) + tickMs - 1) / tickMs }`
- `MacroPlayer.init(tickMs: Int = 10)` stores `tickMs`; all three call sites (:329, :333, :492) pass it.
- Hold clamp (:329, :492): `leafRemainingTicks = macroTicks(forMs: max(holdMs, smkMacroMinHoldMs), tickMs: tickMs)`
  replacing `max(1, macroTicks(forMs: holdMs))`. At the default `tickMs = 10` this equals the old value for every
  `holdMs >= 1` (both give `max(1, ceil(ms/10))` ticks; `holdMs = 0` also gives 1), which is why the existing tests stay
  green. Only Main (`tickMs = 1`) sees exact milliseconds.
- Update the file header comment ("quantizes to the 10 ms scan tick") to describe `tickMs`.

`Sources/SMKCore/HIDTransport.swift`: `func send(_ report: borrowing HIDReport) -> Bool` and
`TransportRouter.send(...) -> Bool` (returns `true` when the selected transport is nil: no transport means nothing to retry).

### 5.2 Main.swift (shared loop)

```swift
// before the loop
// pacing is smk_scan_idle() (platform owned)
let resetHoldScans = smkScans(forMs: smkFactoryResetHoldMs)       // 1000, was 100
... loop body calls smk_scan_idle() instead of vTaskDelay(1)

var macroPlayer = MacroPlayer(tickMs: smkScanPeriodMs)
#if SMK_TARGET_ESP32C6
let batteryPollIntervalScans = smkScans(forMs: smkBatteryPollIntervalMs)   // 20000, was 2000
#endif
// loop end
let sent: Bool = (report != lastSentReport || currentMode != lastSentMode) ? router.send(report, mode: currentMode) : true
if sent { lastSentReport = report; lastSentMode = currentMode }
smk_scan_idle()
```
Details:
- Use `var debouncer = DebouncedMatrix(totalKeys:, policy: .eager)`.
- Keep the send-on-change gate; only commit on `true`. If the transport refuses, the next scan (1 ms later)
  retries with the then-current report, which is correct.
- Replace the stale comments at :204-205 and :282-285.
- `vTaskDelay` is no longer referenced from Main.swift. Update the header comment (:4, :12).
- Boot-time reset hold loop (:207-216) also calls `smk_scan_idle()`; on ARM the first call initialises the pacer, so
  `smk_scan_idle()` must be safe to call before the first scan and have lazily-initialised state.
- Trace hooks under `#if SMK_LATENCY_TRACE` (section 6). With the flag off, the loop contains no reference to
  `LatencyTrace`.

### 5.3 ESP32-C6

- `sdkconfig.defaults`: add `CONFIG_FREERTOS_HZ=1000` (harmless with the default 10 ms scan: the delay is derived from HZ, see I1) with a comment explaining the 1 ms scan option; delete local `sdkconfig`
  (see D2) and verify.
- `Sources/smk/SmkConfig.swift` (already in swift_srcs, so no CMake list change) gains:
  - `@c func smk_now_us() -> UInt32 { UInt32(truncatingIfNeeded: esp_timer_get_time()) }`; `smk_now_ms` the same /1000.
    Needs `esp_timer.h` in `Bridging.h` if not already reachable (it is linked: `esp_timer_get_time` is in the gate ELF; if the
    header is not imported use `@_extern(c, "esp_timer_get_time") func esp_timer_get_time() -> Int64`).
  - `@c func smk_scan_idle()`: `private var lastWake: TickType_t`, initialised on first call with `xTaskGetTickCount()`.
    ```
    let ticks = max(1, TickType_t(CONFIG_FREERTOS_HZ) * smkScanPeriodUs / 1_000_000)
    let delayed = xTaskDelayUntil(&lastWake, ticks)
    if delayed == 0 /* pdFALSE: deadline already passed */ { lastWake = xTaskGetTickCount() }   // resync, no burst
    ```
    `xTaskDelayUntil` is a real function; `vTaskDelayUntil` is a macro and not importable. If the symbol is missing at link time
    (`INCLUDE_xTaskDelayUntil`), fall back to `vTaskDelay(ticks)` (same period, aligned by the tick; no resync needed).
  - Boot warning when `CONFIG_FREERTOS_HZ != 1000` (D2).
- No `smk_platform_poll` on ESP32 (NimBLE and CH9350 run in their own tasks).
- `main/CMakeLists.txt`: add `-DSMK_LATENCY_TRACE` to the swiftc command when `CONFIG_SMK_LATENCY_TRACE` is set, by the same
  mechanism as `smk_config_swift_defs` (:171-199).
- `main/Kconfig.projbuild`: `config SMK_LATENCY_TRACE bool "Log scan period and press-to-send latency" default n`.
- Update the stale comment in `LedStripDriverRMT.swift:319-322`.

### 5.4 RP2040 family (pico, pico_w, pico2, pico2_w, smk_kbd_rp2040)

- `ports/rp2040/PlatformConfig.swift`: replace `vTaskDelay` with
  ```swift
  @_extern(c, "time_us_64") func time_us_64() -> UInt64
  @c func smk_now_us() -> UInt32 { UInt32(truncatingIfNeeded: time_us_64()) }
  @c func smk_now_ms() -> UInt32 { UInt32(truncatingIfNeeded: time_us_64() / 1000) }
  @c func smk_platform_poll() { kb_usb_task(); #if SMK_BOARD_KBD_RP2040 ble_kbd_uart_poll() #endif }
  ```
  Delete the `sleep_ms` extern if unused. `ports/rp2040/BridgingHeader.h` must NOT declare `smk_platform_poll` (a same-module
  definition cannot coexist with an imported prototype).
- Add `ports/common/ScanIdle.swift` to `ports/rp2040/CMakeLists.txt`.
- Pico W BLE: CYW43 runs in pico's background async context, no extra poll.
- Behaviour change to expect: the factory-reset hold becomes a real 1 s (was about 0.1 s), and macros become the real
  duration written by the author (they currently run at roughly 10x speed on RP2040 because 1 tick = 1 ms there).

### 5.5 nRF52840 (nrf52840dk, feather), STM32F4, STM32WB, SAMD21

New `ports/common/SysTickClock.swift` (add to the four CMakeLists; NOT rp2040):
- swift-mmio `@RegisterBlock` for SysTick at 0xE000E010 (CSR bit0 ENABLE, bit1 TICKINT, bit2 CLKSOURCE=core; RVR; CVR) and ICSR
  (0xE000ED04, PENDSTSET bit 26). Follow `ports/stm32f4/GPIORegisters.swift` for the macro shape. CSR/ICSR are 32-bit registers;
  leave multi-bit fields unprojected (the swift-mmio 0.1.1 gotcha in CLAUDE.md).
- `@c func smk_systick_start()`: `RVR = cpuMHz * 1000 - 1`, `CVR = 0`, `CSR = 7`. `cpuMHz` is the existing per-port
  `smkSettleCpuMHz`, renamed `smkCpuMHz` and made non-private in each `GPIORegisters.swift` (the settle function's symbol
  does not change, so its poll-check entries stay valid). Max RVR is 96000-1, well under the 24-bit limit.
- `@c func SysTick_Handler()`: `smkTickMs &+= 1`. Overrides the weak default in the startup file (same mechanism as
  `OTG_FS_IRQHandler` in `ports/stm32f4/UsbHid.swift`). The builder must confirm each startup file declares it weak
  (cmsis-device-f4/wb startups do; check nRF `gcc_startup_nrf52840.S` and SAMD21's startup).
- `@c func smk_now_ms() -> UInt32`: `smkTickMs`.
- `@c func smk_now_us() -> UInt32`: consistent read with a retry loop:
  ```
  repeat { m1 = smkTickMs; v = CVR; pend = ICSR.PENDSTSET; m2 = smkTickMs } while m1 != m2
  ms = m1 &+ ((pend && v > reload / 2) ? 1 : 0)       // counter wrapped, ISR not yet run
  return ms &* 1000 &+ (reload + 1 &- v) / cpuMHz
  ```
  `smkTickMs` must be a volatile-style access: declare it through a one-field swift-mmio-less pattern the repo already uses for ISR
  shared state in `ports/stm32f4/UsbHid.swift`; otherwise LLVM hoists the loads out of the retry loop. That is exactly the
  class of bug `--check-polls` exists for; see section 7.
- Startup call: each port's `platform_glue.c` `main()` calls `smk_systick_start()` right after `smk_clock_init()` (F4, WB, SAMD21),
  and as the first statement on nRF (after `smk_relocate_vector_table()` for the feather). On WB delete the SysTick
  setup and handler from `ble_hid_wb.c` (:219-227 and :666-667) and make `hal_time_ms()` return `smk_now_ms()`.
- Real millisecond clocks for the others: nRF `hal_time_ms()` (`ble_hid_sdc.c:55`) and `tusb_time_millis_api()` on nRF, F4, WB, SAMD21
  return `smk_now_ms()`. This is not strictly required for latency but is the same one-line change per site, and BTstack's timers
  on nRF currently run in "calls", not ms (known gap in CLAUDE.md). It does make BTstack's HCI-init timeouts real on nRF for
  the first time, so treat BLE init on nRF as needing a re-test (Hardware check H9).

Per port `platform_glue.c` (C) / BridgingHeader.h:
- Replace `vTaskDelay(uint32_t)` by `void smk_platform_poll(void)`. Body = exactly the calls the old shim made before its busy loop:
  nRF: `kb_usb_task(); mpsl_glue_poll(); sdc_transport_poll(); btstack_run_loop_embedded_execute_once();`
  F4 and SAMD21: `kb_usb_task();`; WB: `kb_usb_task();` plus `smk_ble_poll()` under `SMK_HAS_REAL_BLE_HID_WB`.
  Delete the busy-wait loop and update the file headers. Replace the prototype in
  `ports/{nrf52840,samd21,stm32f4,stm32wb}/BridgingHeader.h` (lines 50, 29, 32, 38).
- Prototypes for `smk_now_us`, `smk_scan_idle` are NOT needed in the bridging headers: they are same-module Swift `@c` functions
  that Main.swift calls directly.

New `ports/common/ScanIdle.swift` (all five ARM ports):
```swift
private var pacer: ScanPacer? = nil
@c func smk_scan_idle() {
    smk_platform_poll()
    var p = pacer ?? ScanPacer(periodUs: smkScanPeriodUs, now: smk_now_us())
    while p.remainingUs(now: smk_now_us()) != 0 { }      // spin; poll-check pins the loop
    pacer = p
}
```
(Use a `var` global in a non-optional form if Embedded Swift balks at the optional struct global; any equivalent lazy init is fine.)
`smk_platform_poll` runs once per scan, before the wait, so the USB/BLE service sees reports queued by the scan that just ran.

### 5.6 BLE connection parameters

NimBLE (`Sources/smk/BleHelper.swift`):
- At init, before `esp_nimble_enable`, register a listener: `private var gapListener = ble_gap_event_listener()`;
  `ble_gap_event_listener_register(&gapListener, smkGapListenerCb, nil)`. The listener struct must be in permanent storage (global).
- `smkGapListenerCb(event, arg) -> Int32`:
  - `BLE_GAP_EVENT_CONNECT` with `status == 0`: build `ble_gap_upd_params` (`itvl_min`/`itvl_max`/`latency`/`supervision_timeout` from section
    5.1, `min_ce_len = 0`, `max_ce_len = 0`) and call `ble_gap_update_params(event.connect.conn_handle, &params)`. Log rc via `kb_log` on failure.
  - `BLE_GAP_EVENT_CONN_UPDATE` with `status == 0`: `ble_gap_conn_find` and log `itvl` (x1.25 ms), `latency`, `supervision_timeout`
    ("BLE conn: itvl=%u.%02u ms lat=%u"). This is the line Hardware checks H5/H6 read; it is always on (a once-per-update message).
  - Return 0.
- Rejected: reading the handle in `ESP_HIDD_CONNECT_EVENT` (not exposed) or guessing handle 0.
- If `ble_gap_update_params` returns `BLE_HS_EALREADY` the host already started an update; ignore.

BTstack (`ports/common/BleHidGatt.swift`, `packetHandler`, :208-):
- On `HCI_EVENT_META_GAP` (0xE7) with `packet[2] == 0x08` (`GAP_SUBEVENT_LE_CONNECTION_COMPLETE`): handle = LE16 at 4;
  `gap_request_connection_parameter_update(handle, min, max, latency, timeout)` through a new `@_extern(c, ...)` (the header
  `gap.h:1002` returns `int`; bind the real signature, with `hci_con_handle_t` = `UInt16`).
  Also log the same "BLE conn" line on `HCI_EVENT_LE_META` (0x3E) with `packet[2] == 0x03` (connection update complete: status at 3,
  interval LE16 at 6, latency LE16 at 8). Use the same byte-offset helper style as the existing `hciEventPacketGetType` functions
  and verify against `btstack_event.h`.
- Confirm in the first build that BTstack actually forwards `HCI_EVENT_META_GAP` to handlers registered with `hci_add_event_handler`
  (it is emitted through `hci_emit_event` in `hci.c` around :3730). If it does not, use `HCI_EVENT_LE_META`
  subevent 0x01 (connection complete, handle at 4..5) instead.
- Apply to pico_w, pico2_w, smk_kbd_rp2040, nrf52840, stm32wb (the five builds that link `BleHidGatt.swift`).
- Advertising interval (`gap_advertisements_set_params(0x0030,0x0030,...)`, 30 ms) is left alone: it affects reconnect time, not key latency.

### 5.7 USB

`ports/common/usb_descriptors.c:100`: keyboard `TUD_HID_DESCRIPTOR(..., 5)` -> `1`. Leave :105 (raw HID) at 5.
Update the comment above it. TinyUSB's `CFG_TUD_HID_EP_BUFSIZE` 32 is unchanged.

### 5.8 BLE report FIFO (BTstack only)

`ports/common/BleHidGatt.swift`: replace `pendingReport`/`reportDirty` (:117-118) with a `ReportQueue` (5.1).
`send_keyboard_report` pushes and requests `hids_device_request_can_send_now_event`. On `HIDS_SUBEVENT_CAN_SEND_NOW`, `sendPending()` pops
and sends one report; if the queue is still non-empty it requests another can-send event. Disconnect clears the queue. Not connected:
the push is still done (latched, as today: "the report is latched and sent once a host subscribes"), so keep only the newest on
overflow (the `ReportQueue` rule). Without this, two reports inside one connection interval become one.

### 5.9 Transport `send` returns Bool

All implementations of `HIDTransport.send`:
- `ports/*/UsbHid.swift` (rp2040, nrf52840, samd21, stm32f4, stm32wb): `send_wired_report` returns `Bool`: `false` when `tud_hid_n_ready(0)` is false or
  `tud_hid_n_keyboard_report` returns false. `UsbHidTransport.send` returns it.
- `Sources/smk/WiredHidUart.swift:135,154` (CH9350): return `true` (UART TX is fire-and-forget today; unchanged semantics).
- `Sources/smk/BleHelper.swift:164,467` (NimBLE): not connected -> `true` (deliberate drop, as today); `esp_hidd_dev_input_set` rc != 0 -> `false`.
- `ports/common/BleHidGatt.swift`: `true` after the push (the queue owns delivery).
- `ports/rp2040/BleHidPicoW.swift` (#else branch, plain pico) and any stub `makeBleTransport` return `nil` already; no change.
- Update `Tests/SMKCoreTests/TransportRouterTests.swift` for the new return type.
Retry cost when USB is unplugged or suspended: one failed `tud_hid_n_ready` per ms, negligible; the benefit is the host gets the
current state on resume.

### 5.10 Latency trace output on targets without a log sink

`kb_log` is a real sink on ESP32-C6 and the RP2040 family only. For nRF52840/F4/WB the trace code still builds, but its output goes
nowhere; its statistics also live in a global `smkLatencyStats` (`@c`-exported, fixed-size struct) readable with a J-Link/SWD or
`pyocd` memory read (`nm` for the address). SAMD21 reaches its UART debug channel through `kb_log`, so it works once the USB-TTL
adapter is attached. State this limitation in the Kconfig help and CMake option comment. A real log sink for the other ports is
out of scope.

## 6. Latency trace

Gate: `#if SMK_LATENCY_TRACE` around every use in Main.swift. ESP32: Kconfig `SMK_LATENCY_TRACE` (default n) -> `-DSMK_LATENCY_TRACE`.
ARM: CMake `option(SMK_LATENCY_TRACE "..." OFF)` in each of the five port CMakeLists, forwarded as `-DSMK_LATENCY_TRACE` to the swiftc
invocation next to the `SMK_BOARD_*` define; `build_*.sh` need no change (`cmake -DSMK_LATENCY_TRACE=ON` passes through `-D`; document it
in CLAUDE.md's build section).

`LatencyTrace` (pure, SMKCore, no allocation):
```swift
struct LatencyTrace {
    mutating func scanStarted(nowUs: UInt32)                     // period min/max/sum/count; counts periods > 1.5 * smkScanPeriodUs
    mutating func rawEdgeSeen(nowUs: UInt32)                     // first scan start where raw != debounced; idempotent until reportSent
    mutating func reportSent(nowUs: UInt32, scanStartUs: UInt32) // records A = now - scanStart, B = now - firstRawEdge, then clears the edge
    mutating func shouldFlush(nowUs: UInt32, anyKeyDown: Bool) -> Bool   // idle (no key down), >= 1 s since last flush, and anything recorded
    mutating func format(into line: inout InlineArray<128, UInt8>) -> Int // ASCII, NUL-terminated, returns length
}
```
Definitions: A = scan start -> `router.send` returned (pure firmware path: scan, debounce, key events, report build, transport call).
B = first raw contact seen -> `router.send` returned (A plus the debounce wait: about one period with `pressSamples = 2`).
Both min/avg/max in microseconds, with count. Format example:
`[SMK] trace period us min/avg/max=998/1000/1041 late=0 | press A=212/230/301 B=1190/1235/1320 n=7`.
Numbers are formatted with a hand-written decimal routine (no `String`, no printf varargs: `kb_log` takes a C string pointer, and
Embedded Swift string interpolation allocates). Flush only when no key is down, so the print (UART at 115200: about 1-3 ms for 100
characters; USB CDC similar) lands in idle time and shows up as one `late` period rather than corrupting a measured press. Mention
this in the log line description. Main.swift wiring:
```
#if SMK_LATENCY_TRACE
let t0 = smk_now_us(); trace.scanStarted(nowUs: t0)   // top of loop, before matrix.scan()
... after debouncer.update: if rawScan != cleanScan { trace.rawEdgeSeen(nowUs: t0) }
... in the `if sent`-block of a real send: trace.reportSent(nowUs: smk_now_us(), scanStartUs: t0)
... end of loop, before smk_scan_idle(): if trace.shouldFlush(nowUs:, anyKeyDown: cleanScan.any) { kb_log(line) }
#endif
```
`KeyBitset` may need an `isEmpty`/`any` accessor; add it to SMKCore if absent.
Zero cost when off: no code, no data. Verify by gate: the size check runs with the flag off against the baseline, and a manual
`nm | grep -i LatencyTrace` on the gate ELFs must be empty (section 7).

## 7. Verification at build time

Host tests (`SMK_HOST_TESTS_ONLY=1 swift test`), new or changed:
- `DebounceTests` (existing 4 pass unchanged on `.symmetric()`): eager default reports a press on the 2nd sample and not the 1st; a single-sample raw
  spike never reports; `pressSamples=1` reports on the first; release needs 5; bounce within lockout after a press does not produce a release; bounce
  right after a release does not produce a press; a press during the post-release lockout is reported `lockout + pressSamples` samples after the
  release (deferred, not lost); a tap shorter than the lockout still yields one press then a release; keys independent; `symmetric` output equals a
  reference model over a seeded pseudo-random 10 000-sample stream (property check against the old implementation inlined in the test).
- `ScanTimingTests`: `smkScans(forMs:)` (1, 0, 1000, 20_000), `ScanPacer`: steady 1000 us returns the exact remainder; wrap-around at `UInt32.max` (start
  at `0xFFFF_FF00`); late by < half period keeps the rate; late by >= half resyncs; a 50 ms stall yields exactly one immediate scan then normal spacing
  (no burst).
- `MacroPlayerTests` (existing pass unchanged at default `tickMs`): with `tickMs: 1` a `.delay(ms: 30)` ticks 30, `holdMs: 1` holds 10, `holdMs: 15` holds 15,
  text `msPerChar: 1` holds 10; `macroTicks(forMs:tickMs:)` table.
- `ReportQueueTests`: FIFO order, overflow keeps newest, pop on empty, release-to-empty is never the dropped one.
- `LatencyTraceTests`: stats over wrap, `format` golden string byte-for-byte, no flush while a key is down, flush cadence, edge cleared after send.
- `TransportRouterTests`: updated for the `Bool` return (nil transport returns true).

Gate (`tools/build_all.sh --label key-latency --check-polls`): the +2 % size check is against the `6.4.2-phase4` row. Expected delta: debounce
state (+256 B RAM), ScanPacer/queue/tracer code (a few hundred bytes of flash, trace compiled out), SysTick clock (about 300 B on four ports),
minus the deleted busy loops. If any target exceeds 2 %, do not loosen the check: record the cause in
`docs/superpowers/notes/swift64-sizes.md` and ask. Also manually build esp32c6 and pico with the trace ON once (not part of the gate).

`tools/poll_functions.txt` (names are `nm` names; `@c` functions keep their plain C names, so these are easy):
- Keep every existing entry. Do not rename `KeyMatrix.scan`, `smkSettleDelay`, or the settle constants' functions (making
  `smkSettleCpuMHz` non-private as `smkCpuMHz` does not change any symbol). If the mangled names of `scan`/`smkSettleDelay` change for any reason,
  re-run `nm` and update all 11 entries in both blocks.
- Add `smk_scan_idle` for all ten ARM gate targets (`pico`, `pico_w`, `pico2`, `pico2_w`, `smk_kbd_rp2040`, `nrf52840dk`,
  `feather_nrf52840`, `samd21`, `stm32f4`, `stm32wb`): the spin loop must survive as a backward branch.
- Add `smk_now_us` for the five SysTick ports (`nrf52840dk`, `feather_nrf52840`, `samd21`, `stm32f4`, `stm32wb`): the retry loop must survive.
  RP2040 has no loop there. If `ScanPacer.remainingUs` is not inlined into `smk_scan_idle`, find the symbol that holds the loop with `nm` and list that one.
- Add `esp32c6:smk_scan_idle>xTaskDelayUntil` (call survives; replace with `vTaskDelay` if the fallback is used).
- Both volatile-access hazards in this design are the kind `--check-polls` found before (the spin in `smk_scan_idle`, the retry in `smk_now_us`).
  After the first build, disassemble both once by hand (`arm-none-eabi-objdump -d --disassemble=smk_now_us`) and confirm the loads of `smkTickMs` and CVR are inside
  the loop.
- Trace compiled out: `nm -C build_gate/<t>/*.elf | grep -i -E 'LatencyTrace|smkLatencyStats'` must print nothing for every target.
- ESP32: `grep CONFIG_FREERTOS_HZ build_gate/esp32c6/config/sdkconfig.h` must say 1000.

## 8. Expected effect (derived, not measured)

Per press, firmware only (raw contact -> report handed to the transport):

| Target | Before | After |
|---|---|---|
| esp32c6 | about 45 ms avg, 50 worst (5 samples x 10 ms) | about 1.5 ms avg, 2.3 ms worst (0-1 ms to first sample + 1 ms for second sample + about 0.2-0.3 ms work) |
| RP2040 family | about 5.5 ms avg (5 samples x about 1.1 ms) | about 1.5 ms avg |
| nRF52840 | estimate 40-60 ms | about 1.5 ms |
| STM32F4 | estimate 30-40 ms | about 1.5 ms |
| STM32WB | estimate 100 ms | about 1.5 ms |
| SAMD21 | estimate 20-25 ms | about 1.5 ms |

Release: about 5-6 ms in every case (was the same 5 samples x each target's period).

Add the host side: USB `bInterval` 1 gives <= 1 ms (was <= 5 ms); BLE 7.5-15 ms interval gives <= 7.5-15 ms to the next connection event
(worst case 75 ms once only if a controller does not wake for latency, H6). Net on ESP32-C6 over BLE: about 50 ms + (host interval, 30-50 ms for
the unmanaged default of many hosts) -> about 2 + 7.5-15 ms.

Macro/wall-clock invariants: delays, factory-reset hold (1 s), and battery poll (20 s) are the same wall-clock as the ESP32 design intent;
RP2040 reset hold and macro speed become correct (see 5.4).

## 9. Risks

R1. Hardware-unverified by design. Every number above is arithmetic. The trace (section 6) exists to replace it with measurements.
R2. Ghost/EMI single-sample presses are not rejected if `pressSamples` is lowered to 1. Default 2 is the safeguard (D4).
R3. USB endpoint busy drop (fixed by 5.9) and BTstack coalescing (fixed by 5.8). Both only matter now because the loop got faster; do not ship the
    faster loop without them.
R4. Work that can exceed 1 ms inside the loop: `pollBatteryLevel` (ADC oneshot + calibration, every 20 s, ESP32), `rgb?.refreshIfDirty()` (RMT/PIO refresh
    blocks until done: 60 LEDs is about 2 ms; RGB is off on smk_kbd by default, 9 LEDs on the test board is about 0.4 ms), RP2040 flash erase during keymap commit
    (tens of ms, pre-existing), `kb_log` printf on UART. Each shows up as a single late scan; `ScanPacer`/`xTaskDelayUntil` resync rather than burst.
    The macro player's timing stretches by the overrun, which is acceptable (the old design had the same property).
R5. SysTick ownership on nRF52840: MPSL/SDC do not use SysTick (they use RTC0, TIMER0, RADIO and EGU), but this is from reading the usage notes and
    not from hardware. Hardware check H8.
R6. STM32WB removal of its SysTick from `ble_hid_wb.c` changes the BLE init file; its `hal_time_ms` must keep returning increasing milliseconds
    from before `init_ble_hid()` runs. `smk_systick_start()` runs in `main()`, so it does.
R7. Real clocks on nRF/F4/WB/SAMD21 change BTstack/TinyUSB timeouts from "per call" to real time. Correct, but it is the first time that code runs
    with real timing, and none of these ports is hardware verified.
R8. A stale root `sdkconfig` silently keeps HZ=100. Mitigated by the boot warning and tick-derived delay (D2), plus the grep check in section 7.
R9. iOS ignores a 7.5 ms minimum interval (D6); the Apple user may see about 15-30 ms. Accepted.
R10. Peripheral latency 4: `esp_hidd` plus ESP32-C6 controller behaviour for waking on queued data is unverified.
R11. SMKCore build lists: forgetting one of the six lists passes `swift test` and fails at link time on hardware (CLAUDE.md warning). Three new files (ScanTiming, ReportQueue, LatencyTrace)
    go into all six; two new `ports/common` files go into their five/four CMakeLists.
R12. `HIDTransport` protocol change touches every transport; compile-check all 11 targets, not only the one being edited.

## 10. Hardware checks (for the user; USB power meter and a serial console are enough)

H1. ESP32-C6 smk_kbd: build with `SMK_LATENCY_TRACE`, type for 30 s, stop, read the flush line. Expect period avg about 1000 us, max < 1500 us, `A` < 400 us and
    `B` < 2500 us. This is the whole latency claim.
H2. After H1, confirm `grep FREERTOS_HZ sdkconfig` is 1000 and the boot log has no HZ warning.
H3. Hold the (0,0) key at power-on: the factory reset must fire after about 1 s (stopwatch). On a Pico, confirm it is now about 1 s and not about 0.1 s.
H4. Type fast and roll keys for a minute on the real matrix: no doubled letters, no phantom keys. If clean, lower `pressSamples` to 1 (one constant) and repeat. Also hold
    a key and tap its neighbour to look for ghosts (the settle delay is still unverified).
H5. BLE: read the "BLE conn: itvl=..." line on a Mac, a Windows PC, a Linux box and an Android phone, and an iPhone. Record what each granted. Expect 7.5-15 ms on all but iOS.
H6. BLE idle power with the USB meter (or a battery current measurement) before and after: connected, idle 60 s. Then type after 10 s idle and compare the first keystroke's feel and the
    trace `A`/`B`; if the first key after idle is slow, latency 4 is too aggressive for that controller. If the meter shows no growth, raise `smkBleConnLatency`.
H7. A 3-line macro with `holdMs: 10` over BLE at 15 ms interval: every character must arrive (validates the FIFO on BTstack boards; on NimBLE confirms native queueing).
H8. nRF52840: after boot, the SysTick clock advances (trace period 1000 us avg once a `kb_log` sink exists, otherwise read `smkLatencyStats` with a debugger) and MPSL/BLE init still completes.
H9. nRF52840 and STM32WB BLE bring-up regression: `init_ble_hid()` returns and the keyboard advertises (the BTstack timers are now real).
H10. USB: `ioreg -p IOUSB -l -w0 | grep -A5 "SMK Keyboard"` (or Windows USBView / Linux `lsusb -v`) shows `bInterval` 1 on the keyboard interface; plug-unplug during a macro does not hang.
H11. Unplug the USB host (or suspend the machine), press keys, replug: the keyboard still works and the first report is the current state (retry path of 5.9).
H12. ESP32-C6 power: idle current with the meter before and after (expect a few percent more CPU time from the 1 kHz tick; BLE connected, no radio change except latency).

## 11. Follow-ups (not in this work)

- WFI between scans on the ARM ports with the SysTick wake, for power.
- PPCP characteristic and a user-selectable "latency vs power" setting in the configurator.
- A real log/RTT sink for nRF52840/STM32F4/STM32WB so the trace is readable without a debugger.
- Lower `pressSamples` to 1 after H4.
- An optional hold-time reporting of the release lockout in the trace.

## 12. Integration notes (reviewed against the battery and size designs)

Reviewer edits; these supersede earlier text in this document where they differ. Landing order is latency, battery, size.

I1. Hard rule: nothing that needs hardware to prove safe on smk_kbd ships default-on. Sections 4-6 as written would change smk_kbd's scan period, debounce window and BLE link in one default build. Required shape:
- `config SMK_FAST_SCAN` (bool, default n, ESP32-C6 only, in `main/Kconfig.projbuild`) -> `-DSMK_FAST_SCAN` by the `smk_config_swift_defs` mechanism. `smkScanPeriodUs` is `10_000` on ESP32-C6 without it and `1_000` with it and on every ARM target (ARM boards are not smk_kbd, and their old pacing was an uncalibrated busy loop, so there is no behaviour to preserve). Main.swift picks `DebouncePolicy.eager` only when the period is 1 ms (ARM, or ESP32 with `SMK_FAST_SCAN`); otherwise `.symmetric()`, so the default ESP32-C6 loop is behaviourally today's (10 ms, 5 samples) but paced by `xTaskDelayUntil`.
- Everything wall-clock (macro `tickMs`, `smkScans(forMs:)` for the reset hold and battery poll) derives from `smkScanPeriodMs`, so on default ESP32-C6 the reset hold is `smkScans(forMs: 1000)` = 100 scans and the battery poll `smkScans(forMs: 20_000)` = 2000, identical to today. `tickMs = 10` for the macro player there. Add a host test pinning `smkScans` for both periods.
- `config SMK_BLE_FAST_CONN_PARAMS` (bool, default n, ESP32-C6 only): gates only the `ble_gap_update_params` request in 5.6. The GAP listener itself is always registered (it stores the connection handle for the battery item and logs negotiated parameters).
- BTstack ports (pico_w, pico2_w, smk_kbd_rp2040, nrf52840, stm32wb) are not smk_kbd, so 5.6 stays unconditional there.
- `CONFIG_FREERTOS_HZ=1000` stays in `sdkconfig.defaults` unconditionally (needed by the fast option; with the default period it only changes tick granularity and costs the 1 kHz tick ISR, about 0.3 % CPU: H12 measures it). If that is judged unacceptable before hardware data, move it behind `SMK_FAST_SCAN` by overlay, not by Kconfig.
- Update D2/D4/D6 expectations: the "about 1.5 ms" figures hold only with `SMK_FAST_SCAN=y`. The trace (section 6) is the way to confirm that on a board; H1-H4 and H12 are run once with the option on.

I2. Hermetic gate first. The stale root `sdkconfig` makes any `sdkconfig.defaults` edit inert in `tools/build_all.sh` (line 53 `idf.py -B ... build` reads the root file). Do the size design's Step 1 (`-DSDKCONFIG="$PWD/$d/sdkconfig"`) as this item's first commit, not "delete sdkconfig once". Then record `tools/build_all.sh --baseline 6.4.2-latency` after the item lands and point `AGAINST` at it (also fix the CLAUDE.md Gate paragraph, which still names `6.4.2-sdk-2026-11-16`). Every target's size changes here (deleted busy loops, SysTick, queue), so battery and size must not compare against `6.4.2-phase4`.

I3. Shared symbols other items rely on. (a) The always-registered GAP listener in `BleHelper.swift` stores `var smkBleConnHandle: UInt16 = 0xFFFF` (cleared on disconnect) at file scope, non-private; the battery item reuses it and must not register a second listener. (b) ARM `smkTickMs` (SysTickClock.swift) is ARM-only; the battery item's ESP helper is named `smkFreeRtosTickMs`, so the two never collide in flat compilation. (c) `smk_now_ms()`/`smk_now_us()` exist on ESP32-C6 for the battery deadline and trace.

I4. Logging constraints from the size design (it deletes `kbLogDbg(_: String)` and all `String` use on the shipped path): the new "BLE conn: itvl=..." line and all new `kb_log` calls use C-string literals or a fixed-signature `@_extern(c, "printf")` binding with integer arguments (the `kbLogRc` shape), never `String` interpolation or `cond ? "a" : "b"` literals. The trace already formats by hand. Under `SMK_PM_LIGHT_SLEEP` (battery item) the listener must not log after init; guard with the same flag.

I5. Battery interplay. When the battery item's idle mode is on, the loop skips scans while idle, so `LatencyTrace` must not see the resume gap as a period: call `trace.resync()` (new, clears `lastStart`) on leaving idle. `ScanPacer`/`xTaskDelayUntil` resync on the first `smk_scan_idle` after idle automatically (deadline passed -> pdFALSE -> `lastWake` reset). The idle policy relies on the debouncer being fully quiescent: with the 5-sample lockout that holds because idle needs at least 500 ms of empty raw and clean scans; a host test in the battery item asserts nothing else.

I6. Missing pieces added. (a) CLAUDE.md edits: the "Matrix scan loop" paragraph (10 ms/`vTaskDelay`, debounce "threshold=5" and the `Debounce.swift` row), the `MacroPlayer.swift` paragraph ("quantizes to the 10 ms scan tick"), the nRF52840 "No real clock" gap bullet (resolved by `SysTickClock.swift`), `ports/common` table rows for `ScanIdle.swift`/`SysTickClock.swift`, SMKCore table rows for `ScanTiming.swift`/`ReportQueue.swift`/`LatencyTrace.swift` plus the six-lists rule note, the `SMK_LATENCY_TRACE`/`SMK_FAST_SCAN`/`SMK_BLE_FAST_CONN_PARAMS` options, `usb_descriptors.c` `bInterval`, and the `HIDTransport.send -> Bool` contract. (b) `tools/poll_functions.txt`: the `esp32c6:smk_scan_idle>xTaskDelayUntil` entry is valid in the default build (the symbol is compiled either way). (c) `docs/superpowers/notes/swift64-sizes.md` row and paragraph.

I7. Verified against the code during review: `vTaskDelay` appears only at Main.swift:218 and :380; `resetHoldScans = 100` (:211), `batteryPollIntervalScans = 2000` (:288); `CONFIG_FREERTOS_HZ=100` is at sdkconfig:2966 and absent from `sdkconfig.defaults`; `usb_descriptors.c:100` keyboard and `:105` raw HID `bInterval` are both 5; `tools/build_all.sh:16` `AGAINST="6.4.2-phase4"`, `:53` unhermetic idf.py call; `MacroPlayer.swift:13` `macroTicks` rounds up with 10; `BleHidGatt.swift:177-183` single `pendingReport`. The `smkScans` helper takes the period from the same `smkScanPeriodUs` constant, which is what makes the default ESP32-C6 numbers (100 and 2000 scans) come out identical to today.
