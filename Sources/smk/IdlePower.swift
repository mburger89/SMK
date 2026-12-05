// ESP32-C6 idle scan, BLE idle latency and ESP-IDF power management
// (docs/superpowers/specs/2026-11-16-smk-kbd-battery-design.md, section 4).
//
// ESP32-C6 only, and compiled to nothing unless CONFIG_SMK_IDLE_SCAN is on
// (-DSMK_IDLE_SCAN), so a default build is unchanged. The mode tracking itself
// is the host-tested IdlePolicy (Sources/SMKCore/IdlePolicy.swift); this file
// is the hardware side: the "is any key down" probe, the idle wait, the BLE
// latency request, the PM locks and the light-sleep key wake.

#if SMK_IDLE_SCAN

// ---------------------------------------------------------------------------
// FreeRTOS tick helpers
// ---------------------------------------------------------------------------
// Named smkFreeRtos*, not smkTickMs: that is a global on the ARM ports.

let smkFreeRtosTickMs: Int = 1000 / Int(CONFIG_FREERTOS_HZ)

/// Whole FreeRTOS ticks in `ms`, rounded up, at least 1.
func smkFreeRtosTicks(ms: Int) -> UInt32 {
    UInt32(max(1, (ms + smkFreeRtosTickMs - 1) / smkFreeRtosTickMs))
}

@inline(__always)
func smkNowTick() -> UInt32 { UInt32(xTaskGetTickCount()) }

/// Battery poll cadence: the reading changes slowly, and an idle poll is a
/// CPU (and, in light sleep, chip) wake-up.
let smkBatteryPollActiveMs = 20_000
let smkBatteryPollIdleMs = 60_000

// ---------------------------------------------------------------------------
// Idle probe: one read answers "is any key down"
// ---------------------------------------------------------------------------

struct IdleProbe {
    let rowMask: UInt32
    let colMask: UInt32
    let colsAreDriven: Bool

    init(rowPins: [Int32], colPins: [Int32], colsAreDriven: Bool) {
        var r: UInt32 = 0
        var c: UInt32 = 0
        for p in rowPins { r |= UInt32(1) << UInt32(p) }
        for p in colPins { c |= UInt32(1) << UInt32(p) }
        rowMask = r
        colMask = c
        self.colsAreDriven = colsAreDriven
    }

    /// COL2ROW (colsAreDriven): all columns HIGH, so the row of any pressed
    /// key reads HIGH through its diode. Otherwise all rows LOW and a pressed
    /// key pulls its column LOW. `leaveColumnsHigh` keeps the lines driven
    /// afterwards (light sleep needs them driven while the chip sleeps).
    /// @inline(never) keeps it a distinct symbol that must still call the
    /// settle delay (`--check-polls` checks it on the esp32c6_idle overlay build).
    @inline(never)
    func anyKeyPressed(leaveColumnsHigh: Bool) -> Bool {
        if colsAreDriven {
            gpio.outSet = colMask
            smkSettleDelay()
            let pressed = (gpio.input & rowMask) != 0
            if !leaveColumnsHigh { gpio.outClear = colMask }
            return pressed
        } else {
            gpio.outClear = rowMask
            smkSettleDelay()
            let pressed = (gpio.input & colMask) != colMask
            if !leaveColumnsHigh { gpio.outSet = rowMask }
            return pressed
        }
    }

    /// Back to the idle level the full scan expects.
    func releaseColumns() {
        if colsAreDriven { gpio.outClear = colMask } else { gpio.outSet = rowMask }
    }
}

#if SMK_PM_LIGHT_SLEEP
let smkProbeLeavesColumnsHigh = true
#else
let smkProbeLeavesColumnsHigh = false
#endif

// ---------------------------------------------------------------------------
// BLE idle latency: peripheral latency only, never the interval
// ---------------------------------------------------------------------------

/// The idle latency is in force (or its restore is still outstanding).
private var smkBleIdleLatencyApplied = false
/// Restoring the active latency was refused (e.g. BLE_HS_EALREADY while the
/// host is already updating); retried from the main loop.
private var smkBleRestorePending = false
private var smkBleRestoreLastTry: UInt32 = 0
private var smkBleActiveLatency: UInt16 = 0

/// Minimum spacing of restore retries.
private let smkBleRestoreRetryMs = 100

/// The link was dropped: forget any idle-latency state.
func smkBleIdleLatencyReset() {
    smkBleIdleLatencyApplied = false
    smkBleRestorePending = false
}

/// True when `ble_gap_update_params` accepted the request (rc 0).
private func smkBleRequestLatency(_ latency: UInt16) -> Bool {
    var desc = ble_gap_conn_desc()
    guard ble_gap_conn_find(smkBleConnHandle, &desc) == 0 else { return false }
    var params = ble_gap_upd_params()
    params.itvl_min = desc.conn_itvl
    params.itvl_max = desc.conn_itvl
    params.latency = latency
    // Supervision timeout (10 ms units) must exceed 2 * (1 + latency) *
    // interval; iOS wants more, hence +1 s. Interval units are 1.25 ms.
    let needed = (2 * (1 + UInt32(latency)) * UInt32(desc.conn_itvl) * 125 + 999) / 1000 + 100
    params.supervision_timeout = UInt16(min(3200, max(UInt32(desc.supervision_timeout), needed)))
    params.min_ce_len = 0
    params.max_ce_len = 0
    return ble_gap_update_params(smkBleConnHandle, &params) == 0
}

/// Called once per idle entry (true) and once per idle exit (false), from the
/// main task. The applied state only changes when the request was accepted;
/// a refused restore is retried by `smkBleIdleLatencyRetry`.
func smkBleSetIdleLatency(_ idle: Bool) {
    let idleLatency = UInt16(CONFIG_SMK_BLE_IDLE_LATENCY)
    guard idleLatency != 0, smkBleConnHandle != 0xFFFF else { return }
    var desc = ble_gap_conn_desc()
    if idle {
        // Idle again while a restore was outstanding: the idle latency is
        // still the one in force and wanted.
        smkBleRestorePending = false
        guard !smkBleIdleLatencyApplied,
              ble_gap_conn_find(smkBleConnHandle, &desc) == 0 else { return }
        let active = desc.conn_latency
        if smkBleRequestLatency(max(active, idleLatency)) {
            smkBleActiveLatency = active
            smkBleIdleLatencyApplied = true
        }
    } else {
        guard smkBleIdleLatencyApplied else { return }
        if smkBleRequestLatency(smkBleActiveLatency) {
            smkBleIdleLatencyApplied = false
            smkBleRestorePending = false
        } else {
            smkBleRestorePending = true
            smkBleRestoreLastTry = smkNowTick()
        }
    }
}

/// From the main loop on active iterations: retry a refused restore, at most
/// once per `smkBleRestoreRetryMs`.
func smkBleIdleLatencyRetry(nowTick: UInt32) {
    guard smkBleRestorePending else { return }
    guard smkBleConnHandle != 0xFFFF else {
        smkBleIdleLatencyReset()
        return
    }
    guard nowTick &- smkBleRestoreLastTry >= smkFreeRtosTicks(ms: smkBleRestoreRetryMs) else { return }
    smkBleRestoreLastTry = nowTick
    if smkBleRequestLatency(smkBleActiveLatency) {
        smkBleIdleLatencyApplied = false
        smkBleRestorePending = false
    }
}

// ---------------------------------------------------------------------------
// ESP-IDF power management
// ---------------------------------------------------------------------------

#if SMK_PM_DFS

private var smkPmLockCpuMax: esp_pm_lock_handle_t? = nil
private var smkPmLockNoSleep: esp_pm_lock_handle_t? = nil

/// Held while active: CPU at its maximum and no light sleep, so the scan and
/// the latency numbers are exactly those of a build without power management.
private func smkPmAcquireActive() {
    if let l = smkPmLockCpuMax { _ = esp_pm_lock_acquire(l) }
    if let l = smkPmLockNoSleep { _ = esp_pm_lock_acquire(l) }
}

private func smkPmReleaseActive() {
    if let l = smkPmLockCpuMax { _ = esp_pm_lock_release(l) }
    if let l = smkPmLockNoSleep { _ = esp_pm_lock_release(l) }
}

#if SMK_PM_LIGHT_SLEEP

@_extern(c, "gpio_sleep_sel_dis")
func gpio_sleep_sel_dis(_ gpioNum: Int32) -> Int32

@_extern(c, "gpio_wakeup_enable")
func gpio_wakeup_enable(_ gpioNum: Int32, _ intrType: Int32) -> Int32

@_extern(c, "gpio_wakeup_disable")
func gpio_wakeup_disable(_ gpioNum: Int32) -> Int32

@_extern(c, "esp_sleep_enable_gpio_wakeup")
func esp_sleep_enable_gpio_wakeup() -> Int32

@_extern(c, "gpio_install_isr_service")
func gpio_install_isr_service(_ flags: Int32) -> Int32

@_extern(c, "gpio_set_intr_type")
func gpio_set_intr_type(_ gpioNum: Int32, _ intrType: Int32) -> Int32

@_extern(c, "gpio_intr_enable")
func gpio_intr_enable(_ gpioNum: Int32) -> Int32

@_extern(c, "gpio_intr_disable")
func gpio_intr_disable(_ gpioNum: Int32) -> Int32

@_extern(c, "gpio_isr_handler_add")
func gpio_isr_handler_add(_ gpioNum: Int32, _ isr: @convention(c) (UnsafeMutableRawPointer?) -> Void, _ args: UnsafeMutableRawPointer?) -> Int32

private let smkGpioIntrHighLevel: Int32 = 5 // hal/gpio_types.h GPIO_INTR_HIGH_LEVEL

// Matrix pins, kept in a fixed buffer: the ISR must not touch the heap.
private var smkWakeRows = InlineArray<16, Int32>(repeating: 0)
private var smkWakeRowCount = 0
private var smkMainTask: TaskHandle_t? = nil

private func smkRowIsr(_ arg: UnsafeMutableRawPointer?) {
    // Level triggered: without disabling, the interrupt would storm until the
    // main task has run the full scan.
    for i in 0..<smkWakeRowCount { _ = gpio_intr_disable(smkWakeRows[i]) }
    var woken: BaseType_t = 0
    if let t = smkMainTask { vTaskGenericNotifyGiveFromISR(t, 0, &woken) }
    // Without the yield the main task would wait for the next tick before
    // running, adding up to a tick of latency to every first key.
    if woken != 0 { vPortYieldFromISR() }
}

private func smkIdleSleepInit(rowPins: [Int32], colPins: [Int32]) {
    // With tickless idle every GPIO is disabled in light sleep
    // (ESP_SLEEP_GPIO_RESET_WORKAROUND selects PM_SLP_DISABLE_GPIO), which
    // would drop the column drive and the row pull-downs. Each matrix pin
    // opts out so it keeps its configuration while the chip sleeps.
    for p in rowPins { _ = gpio_sleep_sel_dis(p) }
    for p in colPins { _ = gpio_sleep_sel_dis(p) }
    _ = esp_sleep_enable_gpio_wakeup()
    // "Already installed" is fine.
    _ = gpio_install_isr_service(0)
    smkMainTask = xTaskGetCurrentTaskHandle()
    for p in rowPins where smkWakeRowCount < 16 {
        smkWakeRows[smkWakeRowCount] = p
        smkWakeRowCount += 1
        _ = gpio_isr_handler_add(p, smkRowIsr, nil)
    }
}

#endif // SMK_PM_LIGHT_SLEEP

/// Once, after the BLE transport is up and the matrix pins are configured.
func smkPowerInit(rowPins: [Int32], colPins: [Int32]) {
    var cfg = esp_pm_config_t()
    cfg.max_freq_mhz = Int32(CONFIG_ESP_DEFAULT_CPU_FREQ_MHZ)
    cfg.min_freq_mhz = 40
    #if SMK_PM_LIGHT_SLEEP
    cfg.light_sleep_enable = true
    #else
    cfg.light_sleep_enable = false
    #endif
    guard esp_pm_configure(&cfg) == 0 else {
        kb_log("PM: esp_pm_configure failed, power management off")
        return
    }
    _ = esp_pm_lock_create(ESP_PM_CPU_FREQ_MAX, 0, "smk_cpu", &smkPmLockCpuMax)
    _ = esp_pm_lock_create(ESP_PM_NO_LIGHT_SLEEP, 0, "smk_nosleep", &smkPmLockNoSleep)
    smkPmAcquireActive()
    #if SMK_PM_LIGHT_SLEEP
    smkIdleSleepInit(rowPins: rowPins, colPins: colPins)
    #endif
}

#endif // SMK_PM_DFS

// ---------------------------------------------------------------------------
// Idle transitions and the idle wait
// ---------------------------------------------------------------------------

func smkOnEnteredIdle() {
    #if SMK_PM_DFS
    smkPmReleaseActive()
    #endif
    smkBleSetIdleLatency(true)
    #if !SMK_PM_LIGHT_SLEEP
    kb_log("Idle: entered")
    #endif
}

func smkOnLeftIdle(_ probe: IdleProbe) {
    probe.releaseColumns()
    // Pacing restarts from the current tick (otherwise xTaskDelayUntil sees a
    // stale wake time and returns at once, or blocks for ages after a wrap).
    smk_scan_resync()
    #if SMK_PM_LIGHT_SLEEP
    // A row interrupt may have notified the task after the wait returned.
    _ = ulTaskGenericNotifyTake(0, 1, 0)
    #endif
    #if SMK_PM_DFS
    smkPmAcquireActive()
    #endif
    smkBleSetIdleLatency(false)
    #if !SMK_PM_LIGHT_SLEEP
    kb_log("Idle: left")
    #endif
}

/// One idle iteration's wait, no key being down. Returns when a key may have
/// been pressed or the battery deadline is due: without light sleep after one
/// probe period; with it, woken by a row interrupt or the deadline.
func smkIdleWait(untilTick deadline: UInt32) {
    #if SMK_PM_LIGHT_SLEEP
    // Arm. Level triggered, so a key that went down between the probe and
    // here raises the interrupt immediately: no missed edge.
    for i in 0..<smkWakeRowCount {
        let p = smkWakeRows[i]
        _ = gpio_set_intr_type(p, smkGpioIntrHighLevel)
        _ = gpio_wakeup_enable(p, smkGpioIntrHighLevel)
        _ = gpio_intr_enable(p)
    }
    let wait = idleTicksUntil(now: smkNowTick(), deadline: deadline)
    if wait > 0 { _ = ulTaskGenericNotifyTake(0, 1, TickType_t(wait)) }
    // Disarm on every exit.
    for i in 0..<smkWakeRowCount {
        let p = smkWakeRows[i]
        _ = gpio_intr_disable(p)
        _ = gpio_wakeup_disable(p)
    }
    #else
    vTaskDelay(TickType_t(min(idleTicksUntil(now: smkNowTick(), deadline: deadline),
                              smkFreeRtosTicks(ms: Int(CONFIG_SMK_IDLE_PROBE_MS)))))
    #endif
}

#endif // SMK_IDLE_SCAN
