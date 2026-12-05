# smk_kbd battery life: idle scan, link latency, power management

Status: design, not implemented. Branch base: `swift-6.4-adoption` @ 4142160.
Scope: ESP32-C6 build only (`main/`, `Sources/smk/`, one new `Sources/SMKCore/` file).
No other target's source, CMake file or generated output changes.

## 1. Intent

The smk_kbd board is a Li-ion powered BLE keyboard. Today the firmware does the
same work whether a key was pressed a millisecond ago or an hour ago:

- the CPU runs at 160 MHz and runs the full 12-strobe matrix scan every tick;
- the radio stack never sleeps (`# CONFIG_PM_ENABLE is not set`,
  `# CONFIG_BT_LE_SLEEP_ENABLE is not set`, sdkconfig:1614, 2489);
- the battery ADC is polled and notified on a fixed cadence.

The concurrent latency item moves the scan to about a 1 ms period. That alone
makes idle power worse (about 9 % CPU duty on matrix work, see section 6) unless
something takes the work away when nobody is typing. This design supplies that,
plus the two larger savings (BLE peripheral latency while idle, and automatic
light sleep with wake on any key). Risky pieces are behind Kconfig options that
default OFF and are recoverable.

## 2. Goals and non-goals

Goals, in order of risk (lowest first):

1. Idle scan reduction: after N seconds with no key activity, replace the
   per-tick 12-column scan with a single "any key down?" probe, and return to the
   full-rate scan on the first probe hit. Default OFF (Integration notes B1).
2. BLE link: while idle, raise peripheral latency only (not the interval) on the
   existing connection; restore on activity. Battery poll cadence and
   change-only battery notifications. Default OFF (latency 0), Kconfig knob.
3. ESP-IDF power management as a three-way choice: none (default), DFS only,
   DFS + tickless auto light sleep + BLE modem sleep with GPIO wake on any key.
   Default OFF.

Non-goals:

- Deep sleep / power-switch behaviour, a battery discharge curve, other targets.
- Changing the scan period, debounce threshold or BLE active parameters (owned by
  the latency item). This design must not undo them.
- A 32 kHz crystal (impossible on this PCB, section 3.4).
- Gating the PM variants in `tools/build_all.sh` (only default config is gated,
  see section 8).

## 3. Verified facts

### 3.1 Scan loop and matrix (all in Sources/smk/Main.swift, KeyMatrix.swift)

- Main loop: `Main.swift:292-381`. It scans, debounces, processes events, runs the
  macro player, sends only on report change (`Main.swift:366`), polls the battery
  by counting loop iterations (`Main.swift:288-290`, `372-378`: 2000 iterations,
  "roughly 20 s" only because the tick is 10 ms), and ends with `vTaskDelay(1)`
  (`Main.swift:380`). The loop is shared by every target; ESP-only parts are
  already wrapped in `#if SMK_TARGET_ESP32C6`.
- `FREERTOS_HZ=100` (sdkconfig:2966; `build_gate/esp32c6/config/sdkconfig.h:804`).
  Latency item is expected to change that or otherwise get a ~1 ms period.
- `KeyMatrix.scan()` for `colsAreDriven` (`KeyMatrix.swift:82-103`): per column set
  HIGH, `smkSettleDelay()`, read all rows, clear. 12 settle delays of 5 us
  (`smkMatrixSettleMicros`, `KeyMatrix.swift:44`) per scan.
- `DebouncedMatrix.update` (`Debounce.swift`): per-position counter, state flips
  after 5 consecutive disagreeing samples; when raw == stable the counter resets
  to 0. So with `rawScan` empty and `cleanScan` empty every counter is 0
  (nothing is mid-count), which is the precondition for safely stopping the
  debouncer while idle.
- The settle delay is `esp_rom_delay_us` (`GPIORegisters.swift:62-70`), cycle
  counter based, so frequency independent as long as the ROM ticks-per-us value is
  updated by DFS (IDF's `pm_impl` does this on every switch; hardware check H6).
- smk_kbd pins (`boards/smk_kbd.json`, README
  `~/esp/SMK_Keyboard/smk_kbd/README.md`): rows IO0-IO3 + IO5 (inputs, pull-down),
  cols IO6,7,8,14,15,18-23,17 (push-pull). Rows are LP GPIOs.
- COL2ROW: a pressed key conducts column -> row through the diode. Driving ALL
  columns HIGH therefore makes the row of any pressed key read HIGH, so one read
  answers "is any key down". Same VIH margin as the existing per-column scan.

### 3.2 BLE

- NimBLE host + esp_hidd (`BleHelper.swift`). `ble_gap_adv_start(..., cb=nil)`
  (`BleHelper.swift:355`): the app registers no GAP callback today, so it has no
  connection handle. esp_hidd events only give start/connect/disconnect
  (`BleHelper.swift:141-161`).
- Battery: `pollBatteryLevel` (`BatteryMonitor.swift:54-65`) calls
  `smk_ble_set_battery_level` every time, unconditionally.
- sdkconfig today: `# CONFIG_BT_LE_SLEEP_ENABLE is not set` (1614),
  `CONFIG_RTC_CLK_SRC_INT_RC=y` (2287), `CONFIG_ESP_DEFAULT_CPU_FREQ_MHZ=160`
  (2583), `PM_POWER_DOWN_CPU_IN_LIGHT_SLEEP=y`, `PM_SLP_IRAM_OPT=y`,
  `PM_SLEEP_FUNC_IN_IRAM=y` already (2487-2503), console UART0 plus secondary
  USB-Serial-JTAG (2550-2562).

### 3.3 ESP-IDF v6.0.1 (read in `~/.espressif/v6.0.1/esp-idf`)

- `components/bt/controller/esp32c6/Kconfig.in:614-640`: `BT_LE_SLEEP_ENABLE`
  default n; `BT_LE_LP_CLK_SRC` choice, default `MAIN_XTAL`, recommended "if
  external 32.768k XTAL is not available". The other choice (RTC slow clock, our
  `RTC_CLK_SRC_INT_RC`) "supports only legacy ADV and SCAN due to low clock
  accuracy" meaning no connections. So `MAIN_XTAL` is mandatory for a connected
  keyboard with BLE sleep. `bt.c:872,909,931` only wires the sleep callbacks when
  `BT_LE_SLEEP_ENABLE && FREERTOS_USE_TICKLESS_IDLE`: BLE modem sleep IS auto
  light sleep, there is no BLE sleep without tickless idle.
- `components/esp_pm/pm_impl.c:1032-1040`: `PM_DFS_INIT_AUTO` calls
  `esp_pm_configure` with `light_sleep_enable` left at its default (false). Light
  sleep therefore needs our own `esp_pm_configure` call with
  `light_sleep_enable = true`; `PM_DFS_INIT_AUTO` is not used.
- `components/freertos/Kconfig:319-348`: `FREERTOS_USE_TICKLESS_IDLE` depends on
  `PM_ENABLE`; `FREERTOS_IDLE_TIME_BEFORE_SLEEP` default 3 ticks here (8 only if
  `!PM_SLP_IRAM_OPT && HZ>200`; we have `PM_SLP_IRAM_OPT=y`).
- `components/esp_hw_support/Kconfig:142-145`:
  `ESP_SLEEP_GPIO_RESET_WORKAROUND` (default y on C6, sdkconfig:2272) does
  `select PM_SLP_DISABLE_GPIO if FREERTOS_USE_TICKLESS_IDLE`. **With tickless
  idle on, every GPIO is disabled in light sleep.** That would drop our
  column drive and our row pull-downs, so wake-on-key would silently never
  happen. Each matrix pin must opt out with `gpio_sleep_sel_dis(pin)`
  (`esp_driver_gpio/include/driver/gpio.h:538`). This is the single most
  important fact for goal 3.
- `esp_sleep.h:496-511` / `gpio.h:201`: GPIO light-sleep wake =
  `gpio_wakeup_enable(pin, GPIO_INTR_HIGH_LEVEL)` per pin +
  `esp_sleep_enable_gpio_wakeup()` once. Valid while the HP peripherals stay
  powered (`PM_POWER_DOWN_PERIPHERAL_IN_LIGHT_SLEEP` is not set, sdkconfig:2501,
  and must stay unset; if it is ever enabled the `..._on_hp_periph_powerdown`
  variants with an 8-pin mask are required).
- `esp_driver_usb_serial_jtag/src/usb_serial_jtag_connection_monitor.c`: on C6
  `SOC_USB_SERIAL_JTAG_SUPPORT_LIGHT_SLEEP` is not defined
  (`soc_caps.h:313`, commented out), so USB-Serial-JTAG does not work in or after
  light sleep. `USJ_NO_AUTO_LS_ON_CONNECTION` (default n, `Kconfig:17-29`) makes
  the chip refuse automatic light sleep while a USB host is connected.
- `portmacro.h:374,564`: `vPortYieldFromISR()` is a real function, callable from
  Swift, needed after notifying a task from an ISR.
- `soc/esp32c6/clk_tree_defs.h:46-47`: `SOC_EXT_OSC_SLOW_GPIO_NUM = 0`. XTAL_32K_P
  is GPIO0 (N is GPIO1). The smk_kbd PCB uses IO0 and IO1 as ROW0 and ROW1, and
  the PCB README documents no 32 kHz crystal.

### 3.4 Clock conclusion

No external 32 kHz crystal is possible on this board (its pins are matrix rows).
Therefore: keep `CONFIG_RTC_CLK_SRC_INT_RC` for the RTC and select
`BT_LE_LP_CLK_SRC_MAIN_XTAL` for the controller. Consequence: the 40 MHz main
XTAL stays running during light sleep, so the sleep floor is higher than with a
32 kHz crystal (expected hundreds of microamps to about 1 mA instead of tens of
microamps; unverified, H3). The controller's wake timing accuracy is good with
this source, which is why connections are supported.

## 4. Design

### 4.1 Mode model

```
active  --(no activity for idleAfter)-->  idle  --(probe sees a key)--> active
```

Activity this loop iteration = any of: `rawScan != KeyBitset()`,
`cleanScan != KeyBitset()`, `macroPlayer.isActive`, `!result.transitions.isEmpty`.
This keeps the loop active through a key release still being debounced (clean
state non-empty) and through macro playback.

Idle is only entered from a state where raw and clean scans are both empty, so
the debouncer counters are all 0 (3.1) and the debouncer can simply be skipped
while idle. On leaving idle the iteration falls through to a normal full scan.

### 4.2 New file Sources/SMKCore/IdlePolicy.swift (host-testable, ESP-only build)

Pure value type, no hardware, time injected in FreeRTOS ticks (UInt32,
wrapping-safe subtraction, so thresholds are converted ms to ticks by the caller
and no ms multiplication can wrap):

```swift
struct IdlePolicy {
    private(set) var isIdle = false
    private var lastActivityTick: UInt32
    let idleAfterTicks: UInt32            // 0 disables idling entirely
    init(nowTick: UInt32, idleAfterTicks: UInt32)
    /// Call once per loop iteration; returns true on the iteration that
    /// transitions idle -> active ("woke") or active -> idle via the two flags.
    mutating func update(activity: Bool, nowTick: UInt32) -> Transition
    enum Transition { case none, enteredIdle, leftIdle }
}
```

Rules: `activity` sets `lastActivityTick = now` and, if idle, returns `.leftIdle`;
no activity and `now &- lastActivityTick >= idleAfterTicks` while active returns
`.enteredIdle`. In idle, the caller calls `update(activity: probeHit, ...)`.
`idleAfterTicks == 0` never idles. Add the file to `main/CMakeLists.txt`
`swift_srcs` only. The "six lists" rule in CLAUDE.md applies to files every
target compiles; this file is referenced only under `#if SMK_TARGET_ESP32C6`, so
adding it to the other five lists would only add dead code. `Package.swift` globs
the directory, so host tests see it.

Tick conversion helper (in a new ESP-only `IdlePower.swift`, not in SMKCore):
`let smkFreeRtosTickMs = 1000 / Int(CONFIG_FREERTOS_HZ)` (`CONFIG_FREERTOS_HZ` is
visible through `sdkconfig.h` the same way `CONFIG_SMK_RGB_GPIO` already is,
`SmkConfig.swift:54`), `func smkTicks(ms:) -> UInt32 = max(1, ms / tickMs)`.
`xTaskGetTickCount()` for the clock (it is compensated across tickless sleep by
IDF).

### 4.3 Idle probe (Sources/smk/IdlePower.swift, `#if SMK_TARGET_ESP32C6`)

`extension KeyMatrix` (same module, flat compilation; no edit to the shared
`KeyMatrix.swift`, so other targets stay byte-identical):

```swift
@inline(never)
func anyKeyPressed(leaveColumnsHigh: Bool) -> Bool
```

For `colsAreDriven`: `gpio.outSet = allColMask`; `smkSettleDelay()`;
`let r = gpio.input & allRowMask`; if `!leaveColumnsHigh { gpio.outClear =
allColMask }`; return `r != 0`. For the opposite orientation: all rows cleared,
settle, read columns, any bit 0 means pressed, rows set back (parity with `scan`;
not used by the smk_kbd board). Masks are computed once in a lazily built stored
struct next to the matrix (`IdleProbe` holding `colMask`/`rowMask` UInt32), built
in `app_main_swift` next to the `KeyMatrix` init. `@inline(never)` plus the
existing `smkSettleDelay` call keeps it a checkable symbol (section 8).
`func releaseColumns()` does `gpio.outClear = allColMask`.

### 4.4 Main loop changes (Sources/smk/Main.swift)

Rebase onto the latency item first. It introduces the scan period (called
`<scanTicks>` here; use whatever constant it defines and keep the existing
`vTaskDelay(<scanTicks>)` as the active-mode delay). Everything below is inside
`#if SMK_TARGET_ESP32C6 && SMK_IDLE_SCAN`, so other targets compile the same loop
as today.

1. Before the `while true`: build `IdlePolicy(nowTick:, idleAfterTicks:
   smkTicks(ms: CONFIG_SMK_IDLE_AFTER_MS))`, `probe`, and replace the battery loop
   counter (`scansSinceLastBatteryPoll`) by a deadline `nextBatteryPollTick`
   (UInt32, compared with `(now &- next) < 0x8000_0000` style wrap-safe check).
   Reason: loop iterations are no longer a clock once the period changes and the
   loop idles. The battery block stays under `#if SMK_TARGET_ESP32C6`; non-idle
   builds (`SMK_IDLE_SCAN` off) keep the old counter.
2. Top of the loop body, before `matrix.scan()`:
   ```
   if idle.isIdle {
       if !probe.anyKey(matrix) {               // leaveColumnsHigh when sleep mode, see 4.6
           batteryPollIfDue(idleInterval)       // section 4.5
           smkIdleWait(untilTick: nextBatteryPollTick)   // vTaskDelay(probeTicks) or notify-wait
           continue
       }
       _ = idle.update(activity: true, now)     // leftIdle
       smkOnLeftIdle()                          // clear columns, restore link profile, lift PM locks
   }
   ```
3. After `processKeyEvents` and the macro handling, once per iteration:
   `let activity = rawScan != none || cleanScan != none || macroPlayer.isActive || !result.transitions.isEmpty`
   `if idle.update(activity: activity, now) == .enteredIdle { smkOnEnteredIdle() }`.
   The existing send-on-change gate and everything else is untouched; if the loop
   enters idle, the last report is already the empty report (clean scan is empty
   and no macro), so no stuck key is possible. Add an assertion-style check: only
   call `smkOnEnteredIdle()` if `lastSentReport == HIDReport()`; otherwise treat
   as activity (belt and braces against a report that did not clear).
4. Final `vTaskDelay`: unchanged (active mode).
5. Battery cadence: 20 s while active, 60 s while idle (Kconfig-free constants in
   `IdlePower.swift`: `smkBatteryPollActiveMs = 20_000`,
   `smkBatteryPollIdleMs = 60_000`). On a reading, `pollBatteryLevel()` is called
   as today.

`smkIdleWait` without PM: `vTaskDelay(smkTicks(ms: CONFIG_SMK_IDLE_PROBE_MS))`
(default 4 ms, clamped to at least 1 tick; at today's HZ=100 that is 10 ms).
With light sleep, see 4.6.

First-key latency after idle: at most one probe period (4 ms) plus the normal
debounce window of the latency item. The idle probe itself is not debounced; any
single HIGH read sends the loop to full scanning where the usual debounce applies,
so a glitch costs at most one wasted active period.

### 4.5 BLE idle profile and battery notification (Sources/smk/BleHelper.swift, BatteryMonitor.swift)

Design rule: change only peripheral latency, never the interval, so the latency
item's interval choice (and a central's acceptance of it) stays untouched, and
never fight it for the connection handle.

- Add a GAP event listener via `ble_gap_event_listener_register` (host task
  callback for `BLE_GAP_EVENT_CONNECT` / `DISCONNECT`) storing
  `smkBleConnHandle: UInt16` (0xFFFF = none). If the latency item has already
  registered a listener and stores a handle, reuse it instead of registering a
  second one.
- `func smkBleSetIdleLatency(_ idle: Bool)`:
  - no connection or `CONFIG_SMK_BLE_IDLE_LATENCY == 0`: return.
  - `ble_gap_conn_find(handle, &desc)`; on idle remember
    `activeLatency = desc.conn_latency`; request `ble_gap_update_params` with
    `itvl_min = itvl_max = desc.conn_itvl`, `latency = max(activeLatency,
    CONFIG_SMK_BLE_IDLE_LATENCY)`, `supervision_timeout = max(desc.supervision_timeout,
    ceil(2 * (1 + latency) * itvl_ms / 10) + 100)` in 10 ms units (spec rule
    timeout > 2 * (1+latency) * interval; iOS wants a bigger factor, hence the
    margin), `min_ce_len = max_ce_len = 0`. On leaving idle, request the same with
    `activeLatency`. Ignore the return code except a one-line `kb_log` (only in
    builds without PM sleep, see 4.7).
  - Rate: called exactly once per idle entry and once per idle exit. Never from the
    ISR.
- The central may reject or ignore (macOS usually accepts, iOS accepts if
  `itvl*(latency+1) <= 2 s` and timeout rules hold: 7.5 ms x 5 = 37.5 ms, fine).
- `smk_ble_set_battery_level` guard: in `pollBatteryLevel()` only call it when
  the percentage changed, or every 10th poll as a refresh. A poll is a ~1 ms CPU
  wake plus, today, a notification (radio TX) every 20 s.

### 4.6 Power management modes (Kconfig, Main.swift hook, new IdlePower.swift)

Kconfig (section 5) offers `SMK_PM_MODE`:

- `NONE` (default): nothing changes versus today beyond 4.1-4.5.
- `DFS`: `PM_ENABLE`; at boot (right after `makeBleTransport()` in
  `app_main_swift`) call `esp_pm_configure({max_freq_mhz: 160, min_freq_mhz: 40,
  light_sleep_enable: false})`. No tickless idle, no BLE sleep. Isolates DFS risk.
- `LIGHT_SLEEP`: DFS plus `FREERTOS_USE_TICKLESS_IDLE`, `BT_LE_SLEEP_ENABLE`,
  `BT_LE_LP_CLK_SRC_MAIN_XTAL` and `light_sleep_enable: true`; plus the key-wake
  machinery below.

Implemented in `IdlePower.swift` under `#if SMK_PM_DFS` / `#if SMK_PM_LIGHT_SLEEP`
(CMake defines, section 5). Use `@_extern(c, ...)` bindings in the existing
`GPIOInit.swift` style, raw `Int32` for enums, `UnsafeRawPointer?` for handles.
Add `#include "esp_pm.h"`, `"esp_sleep.h"`, `"driver/gpio.h"` and `"freertos/task.h"`
to `Bridging.h` only if the struct/macro types are needed (`esp_pm_config_t` is
easiest imported; `gpio_isr_t` and the FreeRTOS notify functions are plain
`@_extern` bindings), and add `esp_pm` to `REQUIRES` in `main/CMakeLists.txt`.

**PM locks (active mode never sleeps or downclocks).** At init create two locks
via `esp_pm_lock_create`: `ESP_PM_CPU_FREQ_MAX` and `ESP_PM_NO_LIGHT_SLEEP`, and
acquire both. While active (typing, macros, within `idleAfter` of the last key):
CPU at 160 MHz, no light sleep, so the 1 ms scan and the latency item's numbers
are exactly as measured without PM. `smkOnEnteredIdle()` releases both,
`smkOnLeftIdle()` re-acquires both. (Effect: BLE connection events during active
typing do not sleep between events. Typing bursts are short; the saving comes from
idle.)

**Idle sleep path (LIGHT_SLEEP only), replacing the polling `vTaskDelay`:**

Init (`smkIdleSleepInit`, once): for every row and column pin
`gpio_sleep_sel_dis(pin)`; `esp_sleep_enable_gpio_wakeup()`; `gpio_install_isr_service(0)`
(ESP_ERR_INVALID_STATE "already installed" is fine); `gpio_set_intr_type(row,
GPIO_INTR_HIGH_LEVEL)` is NOT set here (done at arm time); register
`gpio_isr_handler_add(row, smkRowIsr, nil)` per row.
Rows already have pull-downs and cols are outputs (GPIOInit.swift).

Idle iteration:
1. `probe.anyKey(leaveColumnsHigh: true)`. A hit leaves idle as in 4.4.
2. Arm: for each row `gpio_set_intr_type(row, HIGH_LEVEL)`, `gpio_wakeup_enable(row,
   HIGH_LEVEL)`, `gpio_intr_enable(row)`. Level triggered, so a key that went down
   between the probe and arming raises the interrupt immediately: no missed edge.
3. Wait: `ulTaskGenericNotifyTake(0, pdTRUE, ticks until nextBatteryPollTick)`.
   Whole chip may light-sleep here; BLE events wake it as needed; the task stays
   blocked.
4. Disarm on every exit: for each row `gpio_intr_disable`, `gpio_wakeup_disable`.
5. Timeout (battery due) loops: probe again (columns still HIGH), poll, re-arm.

ISR `smkRowIsr` (a Swift `@convention(c)` function, no captures): for all 5 row
pins `gpio_intr_disable(pin)` (level interrupt would otherwise storm), then
`vTaskGenericNotifyGiveFromISR(mainTaskHandle, 0, &woken)`; if `woken != 0` call
`vPortYieldFromISR()`. The main task handle is stored at init in a global via
`xTaskGetCurrentTaskHandle()`. Without the yield the main task would wait for the
next tick (up to 10 ms at HZ=100), which would add a tick of latency to every
first key.

`smkOnLeftIdle()` additionally calls `probe.releaseColumns()` so the full scan
starts from its expected all-columns-LOW baseline.

Light sleep cannot start during USB connection when `SMK_PM_LIGHT_SLEEP_ALLOW_USB`
is off (selects `USJ_NO_AUTO_LS_ON_CONNECTION`): development builds stay
flashable and debuggable. The measurement build enables it (section 9).

Ordering caveat for DFS: `esp_rom_delay_us` and the ADC read happen at whatever
the DFS frequency is; the CPU_FREQ_MAX lock covers all active-mode scanning, and
the idle probe is one 5 us settle plus a few register accesses, which is
frequency independent by construction. The battery ADC read in idle runs at 40 or
160 MHz without issue (ADC oneshot, not timing critical).

### 4.7 Logging

`kb_log` writes through the console, including the USJ secondary console. Printing
into a sleeping or host-less USJ can block, so under `SMK_PM_LIGHT_SLEEP` builds
the new code logs nothing after init. Builds with `SMK_PM_MODE` NONE/DFS log one
line per idle transition (`"Idle: entered"`, `"Idle: left"`).

## 5. Kconfig and build plumbing

Append to `main/Kconfig.projbuild` (inside `menu "SMK Keyboard Configuration"`):

```
    config SMK_IDLE_SCAN
        bool "Slow the key scan down when idle"
        default n
        help
            After SMK_IDLE_AFTER_MS without any key activity the firmware stops
            the per-column matrix scan and instead probes "is any key down" with
            one read every SMK_IDLE_PROBE_MS. Any key returns it to full-rate
            scanning on the next probe. Costs at most one probe period of extra
            latency on the first key after a pause.

    config SMK_IDLE_AFTER_MS
        int "Idle after (ms)"
        depends on SMK_IDLE_SCAN
        range 500 60000
        default 3000

    config SMK_IDLE_PROBE_MS
        int "Idle probe period (ms)"
        depends on SMK_IDLE_SCAN
        range 1 50
        default 4
        help
            Rounded up to whole FreeRTOS ticks (10 ms at CONFIG_FREERTOS_HZ=100).
            Ignored when SMK_PM_MODE_LIGHT_SLEEP is on (wake is interrupt driven).

    config SMK_BLE_IDLE_LATENCY
        int "BLE peripheral latency while idle (0 = leave the link alone)"
        depends on SMK_IDLE_SCAN
        range 0 30
        default 0
        help
            While idle the firmware asks the host to let the keyboard skip up to
            this many connection events (interval unchanged). Saves radio
            receive time. The keyboard can still transmit on any event, but if
            the controller does not wake early for a new keypress the first key
            after idle can take up to (latency+1) connection intervals. Set 0 if
            that is measurable (see Hardware checks).

    choice SMK_PM_MODE
        prompt "ESP-IDF power management (EXPERIMENTAL)"
        depends on !SMK_HAS_WIRED_BRIDGE && !SMK_HAS_RGB_BACKLIGHT
        default SMK_PM_MODE_NONE
        help
            NONE: default, no ESP-IDF power management.
            DFS: CPU drops to 40 MHz when nothing needs 160 MHz.
            LIGHT_SLEEP: DFS + tickless idle + BLE modem sleep + automatic
            light sleep with wake on any key. Light sleep disables
            USB-Serial-JTAG while sleeping (ESP32-C6 hardware limit). To recover
            a board that no longer enumerates: hold BOOT (IO9), tap RESET (EN),
            release BOOT, then flash; ROM download mode does not use the
            application's USB stack. Not hardware-verified.

        config SMK_PM_MODE_NONE
            bool "None"

        config SMK_PM_MODE_DFS
            bool "Dynamic frequency scaling only"
            select PM_ENABLE

        config SMK_PM_MODE_LIGHT_SLEEP
            bool "DFS + automatic light sleep + BLE sleep (wake on key)"
            select PM_ENABLE
            select FREERTOS_USE_TICKLESS_IDLE
            select BT_LE_SLEEP_ENABLE
            select BT_LE_LP_CLK_SRC_MAIN_XTAL
    endchoice

    config SMK_PM_LIGHT_SLEEP_ALLOW_USB
        bool "Allow light sleep while USB is connected (breaks serial monitor)"
        depends on SMK_PM_MODE_LIGHT_SLEEP
        default n
        help
            Off (default): while a USB host is connected the chip never
            light-sleeps, so flashing and the serial monitor keep working.
            On: sleeps regardless; USB-Serial-JTAG drops out. Required for
            measuring sleep current through a USB power meter. Recovery:
            BOOT + RESET as described above.

    config SMK_PM_LIGHT_SLEEP_USB_GUARD
        bool
        default y if SMK_PM_MODE_LIGHT_SLEEP && !SMK_PM_LIGHT_SLEEP_ALLOW_USB
        select USJ_NO_AUTO_LS_ON_CONNECTION
```

(`USJ_NO_AUTO_LS_ON_CONNECTION` depends on `PM_ENABLE &&
ESP_CONSOLE_USB_SERIAL_JTAG_ENABLED && ...`; both hold when selected as above.)
Add to `sdkconfig.defaults`: `CONFIG_BT_LE_LP_CLK_SRC_MAIN_XTAL=y` (already the IDF
default; pinned so an IDF default change cannot silently drop connections once
sleep is on). Do not edit the untracked root `sdkconfig`.

`main/CMakeLists.txt` (next to the existing `smk_config_swift_defs`
block): append

```
if(CONFIG_SMK_IDLE_SCAN)         list(APPEND smk_config_swift_defs "-DSMK_IDLE_SCAN") endif()
if(CONFIG_SMK_PM_MODE_DFS OR CONFIG_SMK_PM_MODE_LIGHT_SLEEP)
    list(APPEND smk_config_swift_defs "-DSMK_PM_DFS")
endif()
if(CONFIG_SMK_PM_MODE_LIGHT_SLEEP) list(APPEND smk_config_swift_defs "-DSMK_PM_LIGHT_SLEEP") endif()
```

and add `Sources/SMKCore/IdlePolicy.swift` and `Sources/smk/IdlePower.swift` to
`swift_srcs`, `esp_pm` to `REQUIRES`. Numeric Kconfig values are used in Swift as
`CONFIG_SMK_IDLE_AFTER_MS` etc. (imported macros, the `CONFIG_SMK_RGB_GPIO`
precedent). Because Kconfig on/off flags are unset-when-off CMake variables, the
`if()` form above is required (same comment as the existing block).

Local sdkconfig overlays for building the variants (new, tracked; `tools/sdkconfig.battery_off` is not needed any more, the defaults are the baseline, and `tools/sdkconfig.battery_idle` holds `CONFIG_SMK_IDLE_SCAN=y` and `CONFIG_SMK_BLE_IDLE_LATENCY=9`; the `battery_dfs`/`battery_light*` overlays include the same two lines):
`tools/sdkconfig.battery_dfs` (`CONFIG_SMK_PM_MODE_DFS=y`),
`tools/sdkconfig.battery_light` (`CONFIG_SMK_PM_MODE_LIGHT_SLEEP=y`),
`tools/sdkconfig.battery_light_usb` (light plus
`CONFIG_SMK_PM_LIGHT_SLEEP_ALLOW_USB=y`), `tools/sdkconfig.battery_off`
(`# CONFIG_SMK_IDLE_SCAN is not set`) for the A/B baseline. Build with
`idf.py -B build_battery_<x> -D SDKCONFIG=build_battery_<x>/sdkconfig
-D "SDKCONFIG_DEFAULTS=sdkconfig.defaults;tools/sdkconfig.battery_<x>" -DIDF_TARGET=esp32c6 build`.

## 6. Decisions and rejected alternatives

1. **Idle = single probe plus polling (default) rather than GPIO interrupts.**
   The interrupt/notify path needs ISR code, FreeRTOS notify bindings and
   sleep-time GPIO config: not provable without a board. Polling at 4 ms needs
   none of that and still removes 11/12 of the matrix work. The interrupt path is
   kept only under LIGHT_SLEEP, where it is required (a polling task with expected
   idle below 3 ticks would never allow sleep, and each light-sleep entry costs
   roughly a few hundred us).
   Rejected: slowing the full scan to 10-20 ms when idle. It would need the
   debouncer to run 5 slow samples (50-100 ms first-key delay) or special seeding,
   and still pays 12 settles per tick.
2. **Probe all columns at once** rather than a slow per-column scan: one 5 us
   settle, and identical to what light sleep needs (all columns HIGH).
3. **Time-based battery deadline** replaces the iteration counter, because
   iterations stop being a clock (1 ms active period, 4 ms or blocked idle).
4. **Latency only, never interval, for the idle BLE profile.** Raising the
   interval would make the first keys after a pause slow for the several events
   a parameter update takes to apply (~6 events at 50-70 ms = 300-400 ms), and
   would undo the latency item. Peripheral latency costs nothing if the controller
   wakes for queued data (unverified, hence the knob, default 3).
5. **Read the active interval/latency from `ble_gap_conn_find`** instead of
   hardcoding: zero coupling to whatever the latency item chose.
6. **Three-way PM choice** instead of one switch, so DFS, then sleep, can be
   bisected independently on hardware.
7. **`select` from the project Kconfig** instead of sdkconfig.defaults entries:
   defaults cannot be conditional, and unconditionally enabling PM would change the
   default build.
8. **Own `esp_pm_configure` call**, not `PM_DFS_INIT_AUTO` (which cannot enable
   light sleep, 3.3).
9. **PM locks held while active.** Rejected: letting IDF DFS/sleep freely during
   typing. It would put 40 MHz or wake-from-sleep jitter into the 1 ms scan the
   latency item tuned.
10. **`gpio_sleep_sel_dis` on matrix pins** rather than disabling
    `ESP_SLEEP_GPIO_RESET_WORKAROUND`. The workaround protects unused or floating
    input pins on this chip; our rows are defined (pull-down) so only those pins
    need the opt-out, the rest keep the leakage/ESD protection.
11. **External 32 kHz crystal / RC clock for BLE**: impossible or connection-less
    (3.4). Main XTAL costs sleep floor, accepted.
12. **Deep sleep with ext1 key wake**: loses the BLE link, reconnect adds latency
    and drops the first keypress. Rejected for this item.
13. **Default-on light sleep** rejected by the orchestrator's rule: it can drop the
    link and removes USB console; stays OFF.

## 7. Expected effect

All figures are estimates from datasheet-class numbers and arithmetic, not
measurements. Section 9 replaces them.

Matrix work per active scan: 12 x (5 us settle + about 1 us of register access) plus
about 8 us of debounce over 60 positions, i.e. about 80-90 us per scan.

| scan period | CPU busy in scan code |
|---|---|
| 10 ms (today) | about 0.9 % |
| 1 ms (latency item) | about 8-9 % |
| idle probe, 4 ms | 1 settle plus a few accesses, about 8-10 us per probe, 0.2 % |

At 160 MHz running versus wfi (order 10 mA difference), the 1 ms scan alone would
cost on the order of 1 mA on average. Stage 1 gives that back and then some:
idle scan work drops about 40x versus the 1 ms scan, 3-4x versus today, and idle
wake-ups drop from 1000/s to 250/s (0 in light sleep).

- Goal 1 alone (default config): small absolute saving versus today (the CPU
  already waits in wfi between ticks and BLE is the large idle consumer); its main
  job is to prevent the latency item's 1 ms scan from adding about 1 mA.
- BLE idle latency 3 (goal 2): fewer receive windows in idle; effect scales with
  connection rate and is clearer at short intervals (a 7.5-15 ms interval has
  67-133 events/s, latency 3 skips 3 of every 4).
- DFS only: modest (CPU at 40 MHz instead of 160 MHz when idle; low single-digit
  mA).
- LIGHT_SLEEP: the large step. Radio wakes only for scheduled connection events
  (every 4th at latency 3), CPU and most of the chip sleep between them. Expected
  connected-idle average on the order of 1-4 mA versus tens of mA with no sleep
  (estimate; XTAL kept on for the BLE clock keeps the floor above a 32 kHz
  crystal design).
- Battery: 1000 mAh cell, `hours = 1000 mAh / average mA` (LDO Iq about 55 uA and the
  VBAT divider 2 uA add to the average): 25 mA gives about 40 h, 3 mA gives about
  330 h. Real figures follow from the measurements.

## 8. Build-time verification

1. Host tests, new `Tests/SMKCoreTests/IdlePolicyTests.swift`:
   - no activity before the threshold stays active, `.enteredIdle` exactly at the
     threshold;
   - activity while idle returns `.leftIdle` once, then stays active;
   - activity resets the timer (idle exactly `idleAfter` after the LAST activity);
   - `idleAfterTicks == 0` never idles;
   - UInt32 tick wrap (`lastActivity = UInt32.max - 5`, now = 10) behaves;
   - repeated `update` after `.enteredIdle` with no activity returns `.none`.
   Run `SMK_HOST_TESTS_ONLY=1 swift test`.
2. Gate: `tools/build_all.sh --label battery --check-polls`. Default Kconfig adds
   only `IdlePolicy`, the probe, the GAP listener and a battery guard to esp32c6
   (small; budget is +2 % of 687,976 = +13.7 KB, the `6.4.2-phase4` flash baseline).
   Other 10 targets must report exactly unchanged sizes, which is a built-in test
   that nothing leaked into shared code. Diff
   `docs/superpowers/notes/symbols-esp32c6.txt` via `--symbols-baseline` to see new
   exports only from the new files.
3. New poll entries in `tools/poll_functions.txt` (esp32c6 only; verify the exact
   strings with `nm` on the built ELF, the mangling below is derived by hand from
   the existing `scan` entry):
   - `esp32c6:$e9smk_swift9KeyMatrixV13anyKeyPressedSbyF>$e9smk_swift0A11SettleDelayyyF`
     (the idle probe must still wait the settle time; if the method takes the
     `leaveColumnsHigh:` argument the suffix differs, so take the name from `nm`).
   - Existing `scan` and `smkSettleDelay` entries stay valid only if those
     functions are not renamed or moved. Do not touch them; re-run `--check-polls`.
   The latency item may rename `KeyMatrix.scan` or add a scan variant; whoever
   lands second must re-derive both entries from `nm`.
4. PM variants are NOT in the gate (it builds the default config). Before handing
   over, the builder builds each overlay in section 5 and records flash/RAM in
   `docs/superpowers/notes/swift64-sizes.md` as informational rows (`6.4.2-battery-dfs`,
   `-light`). They must link; `ESP_PM` code adds some KB of IRAM. Also confirm in the
   generated `build_battery_light/sdkconfig`: `CONFIG_PM_ENABLE=y`,
   `CONFIG_FREERTOS_USE_TICKLESS_IDLE=y`, `CONFIG_BT_LE_SLEEP_ENABLE=y`,
   `CONFIG_BT_LE_LP_CLK_SRC_MAIN_XTAL=y`, `CONFIG_PM_SLP_DISABLE_GPIO=y`, and for the
   non-USB variant `CONFIG_USJ_NO_AUTO_LS_ON_CONNECTION=y`.
5. Compile probes to run first (throwaway, in the scratchpad `probe-battery/`):
   that `@_extern` bindings for `gpio_sleep_sel_dis`, `gpio_wakeup_enable`,
   `vTaskGenericNotifyGiveFromISR`, `ulTaskGenericNotifyTake`, `vPortYieldFromISR`,
   `xTaskGetCurrentTaskHandle`, `esp_pm_configure`, `esp_pm_lock_create/acquire/release`
   link, and that a Swift `@convention(c) (UnsafeMutableRawPointer?) -> Void`
   function is accepted as `gpio_isr_t`.

## 9. Measurement procedure (USB power meter)

Setup: battery UNPLUGGED (USB also charges it). Power the board from a wall
charger through the meter, not from the Mac, so the USB-Serial-JTAG host-detect
and enumeration do not influence the reading (and the PHY is not kept busy by a
host). The LDO is linear, so the 5 V side current equals the 3.3 V board current
plus the charger/LDO idle drain (record the unloaded board with the module held in
reset as the floor). Use the meter's accumulated mAh over the window rather than
the instantaneous display when the average is below its resolution.

Pair the keyboard with one fixed host (same host, same distance, same Bluetooth
conditions for every run); disable other Bluetooth traffic nearby if possible.

Builds (each from a clean build dir, in this order, same latency-item parameters):

| label | config |
|---|---|
| B0 | defaults (idle scan off, BLE idle latency 0, PM none): the post-latency baseline |
| B1 | `tools/sdkconfig.battery_idle` (idle scan on, `SMK_BLE_IDLE_LATENCY=9`, see B3) |
| B2 | B1 with `CONFIG_SMK_BLE_IDLE_LATENCY=0` (separates the two items) |
| B3 | B1 + `battery_dfs` |
| B4 | B1 + `battery_light_usb` (USB allowed, otherwise sleep never happens on the meter) |

Scenarios, each after 60 s of settling, with the average of the meter's mAh over
the window divided by its duration:
- S1 idle-connected: paired, connected, no key for 5 min (idle entered after 3 s).
- S2 typing: a fixed sentence at about 5 keys/s for 2 min, repeated 3 times.
- S3 long idle: 30 min connected, no keys (captures battery poll and refresh
  notifications and any slow drift).
- S4 advertising: host Bluetooth off or the pairing removed, 5 min (gives the
  sleep floor and the advertising cost).
Record mA mean, min and max, the meter's mAh, and ambient temperature note.
Report B0 to B4 in one table. Expected ordering: B0 >= B1 ~ B2 > B3 > B4 for S1/S3;
S2 should be about equal across builds (active locks), and any S2 regression in B3
or B4 is a bug.

Latency regression check: the latency item's self-timing build must be run with
B1 and B4 and a key press injected after more than 3 s of idle, to measure the
first-key-after-idle latency (probe period + wake path + any BLE latency
penalty), and compared with the same press during typing.

## 10. Risks

- First key after idle: up to one probe period plus a possible (latency+1)
  interval BLE penalty (3.3 unknown, H4). Mitigation: `SMK_BLE_IDLE_LATENCY=0`
  and shorter `SMK_IDLE_PROBE_MS`, both Kconfig.
- Light sleep on this board is unproven: GPIO state retention of the driven
  columns during sleep, the wake path, whether the BLE link survives with a
  main-XTAL low-power clock at short intervals, USB-Serial-JTAG gone while asleep
  (hardware limit). Defaults OFF; recovery is BOOT+RESET into ROM download mode.
- A keymap upload (BLE GATT `COMMIT` writes NVS) or a macro while asleep: macros
  keep the loop active and hold the locks; an upload arrives while the radio is
  awake and wakes the chip via BLE, but its first packet latency after a long idle
  may be one connection interval (H8).
- A key held at the moment sleep is armed cannot happen (a hit leaves idle before
  arming), but a hardware glitch that keeps a row HIGH makes the loop wake
  immediately each time (no sleep, no harm).
- DFS plus ROM delay accuracy at 40 MHz, mitigated by the CPU max lock during
  scanning (H6).
- Battery poll in idle wakes the chip about once per 60 s; negligible.
- `esp_pm` raises RAM (DRAM/IRAM) use: watch ESP32-C6 RAM in the informational
  size rows.
- Merge risk with the latency item in `Main.swift`: both edit the loop top and
  bottom. Land latency first; the idle block uses its period constant and keeps
  `vTaskDelay(<scanTicks>)` as the active delay.
- Interplay with the factory-reset hold loop (`Main.swift:211-219`) is none: it is
  before the loop and untouched, but its 100 ticks are time-based on HZ, which the
  latency item may change; not this item's concern.

## 11. Hardware checks (for the user)

H1. Default build (B1): board boots, pairs, types; idle after 3 s still wakes on the
    first key with no dropped or doubled characters; a long hold of a key and a
    macro still work (no stuck keys after releasing).
H2. B2 vs B1: S1 current difference attributable to BLE idle latency; first key
    after idle versus first key during typing, with the latency item's self-timing.
    If worse than the budget, set `CONFIG_SMK_BLE_IDLE_LATENCY=0`.
H3. B3 (DFS): connects, types, S1/S2 current; no BLE disconnects over 30 min.
H4. B4 (light sleep, USB allowed): connected link stable for 30 min at the
    latency item's interval, with and without idle latency; S1 current in the
    expected sub-5 mA range (record the real value, including the main-XTAL sleep
    floor from S4); a key press wakes and types normally from sleep, first
    character not lost; no spurious wakes (compare to a build with the row pull-downs
    tested by touching the rows with the key matrix idle).
H5. Light sleep pin state: with a multimeter or scope on a column test point during
    sleep, confirm columns stay HIGH (the `gpio_sleep_sel_dis` opt-out worked); if
    columns read low, wake never fires.
H6. DFS: the idle probe and active scan still read correct keys at 40 MHz (check by
    forcing 40 MHz) and `esp_rom_delay_us` still takes about 5 us.
H7. Recovery: flash a B4 build, confirm the board stops enumerating over USB, then
    BOOT+RESET into download mode and flash a default build successfully. Confirm
    with the non-USB-allow variant (`SMK_PM_LIGHT_SLEEP_ALLOW_USB` off) that the chip
    stays flashable and monitorable with USB attached.
H8. BLE keymap upload from the configurator after 5 minutes of idle on B1 and B4.
H9. Reconnect behaviour: switch the host's Bluetooth off and on during idle in B4;
    the keyboard must re-advertise and reconnect.
H10. Battery reading: still reported and updating on a real cell; change-only
    notifications do not leave the host's displayed percentage stale for more than
    a few minutes (the 10th-poll refresh).

## 12. Integration notes (reviewed against the latency and size designs)

Reviewer edits; these supersede earlier text where they differ. Landing order is latency, battery, size.

B1. Hard rule: stages 1 and 2 were "default ON" but both need a board to prove safe on smk_kbd (first key after idle, BLE controller waking for queued data with latency > 0). They are now default OFF: `SMK_IDLE_SCAN` default n, `SMK_BLE_IDLE_LATENCY` default 0 (edited in the Kconfig text above). The measurement build B1 turns them on through `tools/sdkconfig.battery_idle`. Sections 1, 2, 7 and 8 that say "default config" or "default ON" now mean the overlay builds. The default build then differs from today only by compiled-out code, the change-only battery notification is the one exception: it is also behind `SMK_IDLE_SCAN` (it changes what the host sees), so `pollBatteryLevel` keeps its unconditional notify when the option is off.

B2. Main.swift after latency. The latency item replaces `vTaskDelay(1)` with `smk_scan_idle()` and converts the battery counter to `smkScans(forMs:)`. Where section 4.4 says "keep `vTaskDelay(<scanTicks>)`", read `smk_scan_idle()`. The idle block's `continue` skips `smk_scan_idle()` on purpose (the idle wait owns pacing); the first `smk_scan_idle()` after leaving idle resyncs `xTaskDelayUntil` by itself (deadline passed). On leaving idle also call `trace.resync()` under `SMK_LATENCY_TRACE`. Under `SMK_IDLE_SCAN` the deadline-based battery poll replaces the latency item's scan-count version; without it, the latency item's version stays. Do not run both. The idle tick helper is `smkFreeRtosTickMs`/`smkFreeRtosTicks(ms:)`: `smkTickMs` is a global on the ARM ports (SysTickClock.swift) and the names must not collide. With `CONFIG_FREERTOS_HZ=1000` (latency item) the 4 ms probe is exactly 4 ticks; the "10 ms at HZ=100" remarks no longer apply.

B3. BLE listener ownership. The latency item always registers the GAP listener and exposes `smkBleConnHandle`; this item reuses it and registers nothing (replace the "if the latency item has already ..." hedge). The latency item requests latency 4 when `SMK_BLE_FAST_CONN_PARAMS=y`; `latency = max(activeLatency, SMK_BLE_IDLE_LATENCY)` then makes the old default 3 a no-op, which is why the overlay uses 9 (timeout rule: 5 s > 2 x 10 x 15 ms = 300 ms, fine). If the fast params are off, `activeLatency` is whatever the host chose (usually 0). The latency item's `CONN_UPDATE` log line fires on every idle transition too; it is suppressed under `SMK_PM_LIGHT_SLEEP` (4.7), keep that guard in the shared helper, not in this item's code.

B4. Gate. "Other 10 targets must report exactly unchanged sizes" is valid only against the post-latency row (`6.4.2-latency`, recorded by the latency item); `AGAINST` must be moved there first or the check measures the latency item. esp32c6 default sizes change only by the compiled-out-or-tiny code. Do NOT add the `anyKeyPressed` entry to `tools/poll_functions.txt`: the symbol only exists in an `SMK_IDLE_SCAN` build, and `--check-polls` runs the default gate build and would fail on a missing symbol. Instead disassemble the `battery_idle` overlay build by hand (the hand-derived mangled name must come from `nm`) and note the result in `docs/superpowers/notes/swift64-sizes.md`. If a permanent check is wanted, extend the gate with an optional ESP overlay build; out of scope here.

B5. Size design interplay. All overlay builds must use `-DSDKCONFIG=<dir>/sdkconfig` (already in section 5's command). The size item later switches IDF to `-Os` and silent assertions through its own opt-in overlay; the informational `6.4.2-battery-*` rows are re-measured with that overlay stacked by the size builder, because IRAM text shrinks and `PM_SLP_IRAM_OPT` placement must still link. NimBLE central/observer off (size item) must keep `ble_gap_update_params`, `ble_gap_conn_find` and `ble_gap_event_listener_register` linking: they are connection-role APIs, but the size builder confirms by building the `battery_idle` overlay with and without the size overlay. All new `kb_log` calls here use plain literals (the size item removes `String` from the shipped path: no ternaries of literals, no interpolation).

B6. CLAUDE.md edits this item owes: the ESP32-C6 Kconfig section (new options, all default off, the experimental PM choice and its BOOT+RESET recovery), file tables (`IdlePolicy.swift` in SMKCore as the ESP-only exception to the six-lists rule: referenced only from `#if SMK_TARGET_ESP32C6`, so only `main/CMakeLists.txt` lists it; `IdlePower.swift` ESP-only), and the smk_kbd section's battery text (the measurement procedure lives in this spec).

B7. Checked against the code: `Main.swift` battery counter at :288/:374, `vTaskDelay(1)` at :380, `ble_gap_adv_start(..., nil, ...)` at BleHelper.swift:355 (no GAP callback), `sdkconfig` has no `PM_ENABLE` or BLE sleep. No factual errors found in the IDF claims that are checkable from the repo; the IDF-source claims in 3.3 were not re-read in this review and stay builder verification items (section 8.5 probes).
