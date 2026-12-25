// The Swift Programming Language
// https://docs.swift.org/swift-book

// Platform functions the shared scan loop calls -- smk_scan_idle (pacing:
// ESP32-C6 Sources/smk/SmkConfig.swift, every ARM port ports/common/ScanIdle.swift),
// smk_now_us, kb_log, smk_default_mode_is_wired, and the per-target HID transport factories
// makeBleTransport()/makeWiredTransport() -- need no declaration in this
// file. On each target they are either a same-module Swift definition
// (ESP32-C6: BleHelper.swift/WiredHidUart.swift/SmkConfig.swift; RP2040:
// BleHidPicoW.swift/ports/common/BleHidGatt.swift/UsbHid.swift/
// PlatformConfig.swift; the other ARM ports: UsbHid.swift, plus
// ports/common/BleHidGatt.swift on nRF52840 and STM32WB), or a C function
// whose prototype the target's bridging header already imports: the
// FreeRTOS calls on ESP32-C6 (Sources/smk/Bridging.h), and the
// platform_glue.c / BleHidSdc.swift-backed ones (smk_platform_poll) via
// ports/{nrf52840,samd21,stm32f4,stm32wb}/BridgingHeader.h. A redundant
// @_extern(c, ...) here would only shadow the imported prototype, and a
// same-module Swift definition can't coexist with one at all ("invalid
// redeclaration").
//
// The factories return `any HIDTransport` (Sources/SMKCore/HIDTransport.swift);
// the loop sends reports through a TransportRouter and never calls
// send_keyboard_report/send_wired_report directly.

// RGB backlight config (smk_has_rgb_backlight/smk_rgb_gpio) — both boards
// that compile RGBLighting.swift in (ESP32-C6 via -DSMK_RGB_AVAILABLE in
// main/CMakeLists.txt; smk_kbd_rp2040 and ortho60_rp2040 via SMK_RGB_AVAILABLE in
// ports/rp2040/CMakeLists.txt) now provide these as plain, same-module
// Swift functions — ESP32-C6 in SmkConfig.swift, RP2040 in
// ports/rp2040/LedStripDriverPIO.swift (Task 10). No @_extern declaration
// needed or permitted here for either: a same-module Swift definition can't
// coexist with an @_extern(c, ...) forward declaration of the same name
// ("invalid redeclaration").

// Loads this board's compiled-in default keymap -- the binary payload
// generated from boards/<name>.json into
// Sources/SMKCore/DefaultKeymapGenerated.swift by ./generate_default_keymap.sh.
//
// Every board takes this path. The five bring-up boards that used to parse
// their own JSON literal here were migrated when cJSON was retired
// (docs/superpowers/specs/2026-08-21-retire-cjson-design.md); the layout a
// board gets is selected by the same SMK_BOARD_* flags that used to select
// its literal, in the generated file's own `#if` chain.
//
// The board's GPIO matrix comes from the *same* payload, via
// `Config(payload:)` in app_main_swift below -- one artifact, so the matrix
// and the layers cannot disagree about how many rows and columns exist.
func loadCompiledDefaultKeymap(into engine: inout LayerEngine) {
    engine.loadKeymap(defaultKeymapBytes.span)
}

// Applies the layer effects `MacroPlayer.tick()` handed back for a `.layer`
// macro step (or for the end of a macro run) -- the player is pure and
// cannot call these itself (see MacroPlayer.swift's `LayerEffect` doc
// comment), so this main-loop arbitration is the only place that does.
// `.momentary`/`.toggle` mirror the press-transition half of
// `KeyEventProcessing.processKeyEvents`'s `.momentaryLayer`/`.toggleLayer`
// handling. `.momentaryRelease` is the player's own doing, not a macro
// step: it releases a momentary layer the same run pushed earlier, emitted
// when that run terminates (clean finish or an abort alike) so a momentary
// layer never stays stuck active with no macro left to release it -- there
// is no "release layer" step type a macro author could write themselves.
// Applied in order, since a single tick can carry more than one effect
// (consecutive `.layer` steps each consume no tick of their own, and a
// terminating tick's pushes-just-now precede that same tick's releases).
func applyMacroLayerEffects(_ effects: [LayerEffect], to engine: inout LayerEngine) {
    for effect in effects {
        switch effect {
        case .momentary(let layer, let count):
            // `count` collapses what used to be `count` separate
            // `.momentary` entries (one per push within a tick, or across
            // a whole run for the matching release below) into one -- see
            // `LayerEffect`'s doc comment. Applying it via `count`
            // individual pushes is exactly equivalent, since
            // `addMomentaryLayer` only ever increments one per-layer `Int`.
            for _ in 0..<count {
                engine.addMomentaryLayer(layer)
            }
        case .toggle(let layer):
            engine.toggleLayer(layer)
        case .momentaryRelease(let layer, let count):
            for _ in 0..<count {
                engine.removeMomentaryLayer(layer)
            }
        }
    }
}

#if SMK_LATENCY_TRACE
// Also readable with a debugger/SWD memory read on ports with no kb_log sink
// (nRF52840, STM32F4, STM32WB; `nm` for the address).
var smkLatencyStats = LatencyTrace()
#endif

@c
func app_main_swift() {
    kb_log("Initialising SMK Keyboard...")

    // Board pin map. Exactly one board's layout is compiled in, selected by
    // the build's SMK_BOARD_* flag (ports/*/CMakeLists.txt for every target
    // except ESP32-C6, whose main/CMakeLists.txt defines SMK_BOARD_TEST_BOARD
    // only when Kconfig's SMK_BOARD choice selects the test board, and
    // otherwise defines nothing so the generated file's `#else` -- the
    // reference smk_kbd board -- applies; see main/Kconfig.projbuild for why
    // that one target picks its board via Kconfig rather than a hardcoded
    // CMake define). The layouts themselves live in boards/*.json.
    //
    // All boards share the same keymap-cell vocabulary, but NOT the same
    // matrix topology: smk_kbd_rp2040, the ESP32-C6 smk_kbd board and the
    // SMK test board are all COL2ROW (`colsAreDriven: true` -- diode anode
    // at the column/switch side), while nrf52840dk is the opposite
    // (`colsAreDriven: false`) -- see KeyMatrix.swift for what that flag
    // changes about the scan direction.
    //
    // Both the matrix and the layers come from the one compiled-in binary
    // payload. It is decoded twice on purpose -- once here for the matrix,
    // once in loadCompiledDefaultKeymap below for the layers -- rather than
    // adding a payload-taking entry point to LayerEngine for a boot-time-only
    // saving of a few hundred bytes of transient allocation.
    //
    // Note this is always the *compiled-in* payload, never a stored one: an
    // uploaded keymap carries its own rows/cols header, but letting it
    // re-map GPIO would let a configurator bug leave a board unable to scan
    // even the keys needed to recover. A stored keymap contributes layers
    // and macros only (see the store path further down).
    let cfg: Config
    do { cfg = Config(payload: try decodeKeymapPayload(defaultKeymapBytes.span)) }
    catch {
        // Unreachable short of a generator bug -- these bytes are compiled
        // in, not read from storage. An empty Config makes the check below
        // fail loudly rather than scanning undefined pins.
        kb_log("Critical Error: compiled-in keymap payload did not decode")
        cfg = Config()
    }
    // A board may legitimately declare no matrix at all (both rows and cols
    // empty): feather_nrf52840 is a USB/storage bring-up board with no
    // switches wired, so it declares 0x0 precisely so no GPIO is touched.
    // Exactly one of the two empty is an invalid config. Neither case may
    // stop the firmware: both run as a zero-key board, so USB (and with it
    // the keymap upload channel) stays reachable. The only difference is the
    // log line. A zero-key board gets empty pin lists below, which makes
    // KeyMatrix touch no GPIO and scan()/DebouncedMatrix/processKeyEvents
    // all iterate over zero keys (no index, no division: `i / colCount` sits
    // inside a 0..<0 loop); the factory-reset hold reads position 0 of an
    // empty bitset, which is simply false.
    let hasMatrix = !cfg.rowPins.isEmpty && !cfg.colPins.isEmpty
    if !hasMatrix {
        if cfg.rowPins.isEmpty && cfg.colPins.isEmpty {
            kb_log("No matrix defined for this board: running USB and storage only")
        } else {
            kb_log("Critical Error: matrix has rows or columns but not both, running without a matrix")
        }
    }
    let rowPins: [Int32] = hasMatrix ? cfg.rowPins : []
    let colPins: [Int32] = hasMatrix ? cfg.colPins : []

    // Initialize Hardware with dynamic pins
    let matrix = KeyMatrix(rowPins: rowPins, colPins: colPins, colsAreDriven: cfg.colsAreDriven)
    // The eager-press policy's sample counts are tuned for a 1 ms scan period;
    // the default ESP32-C6 build scans every 10 ms and keeps the symmetric
    // 5-sample debounce exactly as before (see smkScanIsFast in ScanTiming.swift).
    // SMK_SYMMETRIC_DEBOUNCE (CMake -DSMK_EAGER_DEBOUNCE=OFF on the ARM ports) forces the
    // symmetric policy at any scan period.
    #if SMK_SYMMETRIC_DEBOUNCE
    let debouncePolicy: DebouncePolicy = .symmetric()
    #else
    let debouncePolicy: DebouncePolicy = smkScanIsFast ? .eager : .symmetric()
    #endif
    var debouncer = DebouncedMatrix(totalKeys: rowPins.count * colPins.count, policy: debouncePolicy)
    var engine = LayerEngine()
    var report = HIDReport()

    // Per-key RGB backlight — opt-in, off by default. The stock smk_kbd
    // PCB has no SK6812MINI-E chain (just a fixed charge-status LED), so
    // there's nothing to drive unless you've wired one up yourself. Enable
    // via `idf.py menuconfig` -> SMK Keyboard Configuration ->
    // SMK_HAS_RGB_BACKLIGHT, and set SMK_RGB_GPIO to match your wiring
    // (defaults to IO16, the PCB's one documented spare/unconnected pad).
    // Guarded against colliding with a matrix pin, since GPIO0 (the old
    // hardcoded default) is ROW0 here and would silently break scanning.
    #if SMK_RGB_AVAILABLE
    var rgb: RGBLighting? = nil
    if hasMatrix && smk_has_rgb_backlight() != 0 {
        let ledPin = smk_rgb_gpio()
        if rowPins.contains(ledPin) || colPins.contains(ledPin) {
            kb_log("RGB backlight disabled: SMK_RGB_GPIO collides with a matrix pin")
        } else {
            // makeLEDChain never returns nil today: neither driver's init
            // reports failure (a failed RMT init just leaves it not-ready,
            // and every later call is a no-op), so "enabled" is logged as before.
            if let chain = makeLEDChain(gpio: ledPin, count: rowPins.count * colPins.count) {
                rgb = RGBLighting(chain: chain, rowCount: rowPins.count, colCount: colPins.count)
                kb_log("RGB backlight enabled")
            }
        }
    }
    #endif

    // Initialize BLE Link. makeBleTransport() runs the board's BLE init, and
    // returns nil on boards with no BLE -- including the Feather nRF52840
    // bring-up board, whose scope is USB HID enumeration only (see
    // CLAUDE.md's Feather nRF52840 Express section): it never calls
    // init_ble_hid().
    let ble = makeBleTransport()

    // Battery-level reporting (smk_kbd board / ESP32-C6 only — see
    // BatteryMonitor.swift). RP2040/nRF52840 have no VBAT ADC divider
    // wired to this firmware and no esp_hidd Battery Service, so this is
    // a no-op there rather than a stub function that would need externing.
    #if SMK_TARGET_ESP32C6
    initBatteryMonitor()
    #endif

    // ESP-IDF power management (EXPERIMENTAL, default off): after the BLE
    // transport and the matrix pins exist. See IdlePower.swift.
    #if SMK_PM_DFS
    smkPowerInit(rowPins: rowPins, colPins: colPins)
    #endif

    // Initialize Wired Link — nil unless this board actually has a wired
    // link (the CH9350 bridge per Kconfig SMK_HAS_WIRED_BRIDGE on ESP32-C6;
    // native USB everywhere else). The smk_kbd board doesn't have the
    // bridge: its UART1 RX pin (GPIO20) is also a matrix column, so
    // claiming it for UART would break scanning.
    let wired = makeWiredTransport()
    let hasWiredBridge = wired != nil
    let router = TransportRouter(ble: ble, wired: wired)

    var currentMode: ConnectionMode = (hasWiredBridge && smk_default_mode_is_wired() != 0) ? .wired : .bluetooth
    // if/else, not a ternary of literals: a ternary becomes a String and links String.utf8CString.
    if currentMode == .wired { kb_log("Default connection mode: WIRED") }
    else { kb_log("Default connection mode: BLUETOOTH") }
    #if SMK_AUTO_CONNECTION
    var auto = AutoConnection()
    var releaseRetries = 0 // scans a refused release report has been offered again
    currentMode = auto.mode(usbMounted: smkUsbMounted(), usbSuspended: smkUsbSuspended())
    kb_log("Connection mode: AUTOMATIC")
    #endif

    // Factory-reset escape hatch: hold the key at row 0 / col 0 during boot
    // to erase the stored keymap and fall back to the compiled default.
    // Counted in scans of the shared scan period (smk_scan_idle() below paces
    // both this loop and the main one), so the hold is smkFactoryResetHoldMs
    // of wall-clock time whatever the period is: 100 scans at 10 ms, 1000 at
    // 1 ms. (On RP2040 it used to be ~0.1 s, since a "tick" there was 1 ms.)
    // This runs before the store is even
    // consulted, so it works even if a bad uploaded keymap somehow makes
    // the upload/erase command itself unreachable.
    let resetHoldScans = smkScans(forMs: smkFactoryResetHoldMs)
    var resetHeld = true
    for _ in 0..<resetHoldScans {
        if !matrix.scan()[0] { // row 0, col 0
            resetHeld = false
            break
        }
        smk_scan_idle()
    }
    if resetHeld {
        platformKeymapStorage.erase()
        kb_log("Factory reset: stored keymap erased, using compiled default")
    }

    // Load a previously-uploaded keymap from the on-device store in place
    // of the compiled default. keymapBufSize must exceed the store's
    // SMK_KEYMAP_MAX_LEN (4085) -- the buffer now holds a raw binary
    // (frame version 2) payload, not a null-terminated JSON C string, so
    // the old "+1 for the null terminator" no longer applies; kept as
    // slack above smkKeymapMaxLen regardless. Stays a heap array: it is
    // filled once at boot, never per report, and 4 KB is too much to put
    // on the smaller ports' main stacks.
    let keymapBufSize = 4096
    var keymapBuf = [UInt8](repeating: 0, count: keymapBufSize)
    var loadedFromStore = false
    // Declared outside the `if !resetHeld` block: load(into:)'s return
    // is also the exact payload byte count `loadKeymap(_:)`'s span below
    // needs, not just a load/no-load flag.
    var storedLen: Int?
    if !resetHeld {
        var span = keymapBuf.mutableSpan
        storedLen = platformKeymapStorage.load(into: &span)
        if storedLen != nil {
            loadedFromStore = true
        }
    }

    if loadedFromStore {
        // load(into:) already ran smkKeymapFrameValidate (magic,
        // frameVersion == 2, length, CRC32) before returning a
        // non-nil length, so what's sitting in keymapBuf is a
        // validated version-2 binary payload -- decode it as one, not as
        // a JSON C string (the two used to be the same null-terminated
        // buffer by coincidence; they have not been since the frame
        // format moved to binary). Span storedLen, the real payload byte
        // count, not keymapBufSize (the buffer's capacity) --
        // decodeKeymapPayload refuses trailing bytes by design, so a span
        // longer than the actual payload makes it reject good data instead
        // of accepting garbage.
        engine.loadKeymap(keymapBuf.span.extracting(0..<storedLen!))
        if engine.keymaps.isEmpty {
            kb_log("Stored keymap invalid, falling back to compiled default")
            loadCompiledDefaultKeymap(into: &engine)
        } else {
            kb_log("Loaded keymap from on-device store")
        }
    } else {
        loadCompiledDefaultKeymap(into: &engine)
    }

    let totalKeys = rowPins.count * colPins.count
    let colCount = colPins.count
    var lastScan = KeyBitset()
    // Last report/mode actually handed to a transport — the send-on-change
    // gate at the bottom of the scan loop compares against these.
    var lastSentReport = HIDReport()
    var lastSentMode = currentMode
    var pressedActions: [KeyAction] = [KeyAction](repeating: .none, count: totalKeys)
    // Macro timing is in wall-clock ms: the player ticks once per scan.
    var macroPlayer = MacroPlayer(tickMs: smkScanPeriodMs)

    #if SMK_TARGET_ESP32C6
    // Battery voltage changes slowly, so polling it every scan tick would
    // just waste ADC conversion time for no benefit. Counted in scans of the
    // shared scan period: smkBatteryPollIntervalMs (20 s) is 2000 scans at the
    // default 10 ms and 20000 at 1 ms.
    #if SMK_IDLE_SCAN
    // Under the idle scan iterations stop being a clock (the loop idles, and
    // may block), so the poll is a FreeRTOS-tick deadline instead.
    var nextBatteryPollTick = smkNowTick() &+ smkFreeRtosTicks(ms: smkBatteryPollActiveMs)
    let probe = IdleProbe(rowPins: rowPins, colPins: colPins, colsAreDriven: cfg.colsAreDriven)
    var idle = IdlePolicy(nowTick: smkNowTick(),
                          idleAfterTicks: smkFreeRtosTicks(ms: Int(CONFIG_SMK_IDLE_AFTER_MS)))
    #else
    let batteryPollIntervalScans = smkScans(forMs: smkBatteryPollIntervalMs)
    var scansSinceLastBatteryPoll = 0
    #endif
    #endif

    while true {
        #if SMK_IDLE_SCAN
        if idle.isIdle {
            // Nobody is typing: one "any key down" read instead of the full
            // matrix scan. A hit leaves idle and falls through to a normal
            // full scan this very iteration. `continue` skips smk_scan_idle()
            // on purpose: the idle wait owns the pacing, and the first
            // smk_scan_idle() after leaving idle resyncs by itself.
            let now = smkNowTick()
            if !probe.anyKeyPressed(leaveColumnsHigh: smkProbeLeavesColumnsHigh) {
                if idleTickReached(now: now, deadline: nextBatteryPollTick) {
                    pollBatteryLevel()
                    nextBatteryPollTick = now &+ smkFreeRtosTicks(ms: smkBatteryPollIdleMs)
                }
                smkIdleWait(untilTick: nextBatteryPollTick)
                continue
            }
            _ = idle.update(activity: true, nowTick: now)
            smkOnLeftIdle(probe)
            #if SMK_LATENCY_TRACE
            smkLatencyStats.resync()
            #endif
        }
        #endif
        #if SMK_LATENCY_TRACE
        let t0 = smk_now_us()
        smkLatencyStats.scanStarted(nowUs: t0)
        #endif
        let rawScan = matrix.scan()
        let cleanScan = debouncer.update(rawScan: rawScan)
        #if SMK_LATENCY_TRACE
        smkLatencyStats.observeScan(raw: rawScan, clean: cleanScan, nowUs: t0)
        #endif

        #if SMK_AUTO_CONNECTION
        let autoMode = auto.mode(usbMounted: smkUsbMounted(), usbSuspended: smkUsbSuspended())
        if autoMode != currentMode {
            currentMode = autoMode
            if currentMode == .wired { kb_log("Connection switched to: WIRED") }
            else { kb_log("Connection switched to: BLUETOOTH") }
        }
        #endif

        let result = processKeyEvents(
            cleanScan: cleanScan,
            lastScan: lastScan,
            keyCount: totalKeys,
            colCount: colCount,
            pressedActions: &pressedActions,
            engine: &engine,
            hasWiredBridge: hasWiredBridge,
            currentMode: &currentMode
        )
        lastScan = cleanScan

        if !macroPlayer.isActive, let slot = result.macroEvents.first,
           let macro = engine.macros.first(where: { $0.id == slot }) {
            macroPlayer.start(macro)
        }

        if macroPlayer.isActive {
            switch macroPlayer.tick() {
            case .report(let r, let layerEffects):
                report = r
                applyMacroLayerEffects(layerEffects, to: &engine)
            case .finished(let layerEffects):
                // No lastScan reset here, deliberately: processKeyEvents
                // runs every tick against the live matrix regardless of
                // macro state, so a key released mid-playback is already
                // observed the instant it happens -- nothing to repair
                // once the macro ends. A still-held macro key is exactly
                // that case: lastScan already shows it down, so this
                // frame's report clear does NOT produce a fresh press on
                // the next tick, and the macro fires once per press
                // rather than auto-repeating for as long as the key is
                // held. Forcing lastScan back to all-false here was tried
                // and reverted -- it reintroduced the "Repeat while held"
                // behavior this project deliberately dropped elsewhere for
                // having no model field behind it.
                report = HIDReport()
                applyMacroLayerEffects(layerEffects, to: &engine)
            case .idle: break
            }
        } else {
            report = result.report
        }

        #if SMK_RGB_AVAILABLE
        for t in result.transitions {
            if t.pressed {
                rgb?.setKey(row: t.position.row, col: t.position.col, r: 255, g: 255, b: 255)
            } else {
                rgb?.setKey(row: t.position.row, col: t.position.col, r: 0, g: 0, b: 0)
            }
        }
        rgb?.refreshIfDirty()
        #endif

        for event in result.connectionEvents {
            switch event {
            case .toggled(let mode):
                if mode == .wired { kb_log("Connection switched to: WIRED") }
                else { kb_log("Connection switched to: BLUETOOTH") }
            case .ignored:
                kb_log("toggle_conn ignored: this board has no wired HID bridge")
            }
        }
        #if SMK_AUTO_CONNECTION
        // processKeyEvents has already flipped currentMode: hold that choice.
        if result.connectionEvents.contains(where: { $0 != .ignored }) {
            auto.pin(currentMode)
        }
        #endif

        // Send only when the report actually changed (or the transport mode
        // did) — HID hosts only need deltas. The previous unconditional
        // per-tick send meant a connected BLE host received a ~100Hz
        // notification stream around the clock (observed live against an
        // iPhone: thousands of identical notify procedures), wasting
        // airtime and battery on every target.
        //
        // The transport can refuse (USB IN endpoint still busy: reachable at
        // a 1 ms scan with a 1 ms endpoint interval). Then nothing is
        // recorded as sent, and the next scan offers the then-current report
        // again instead of silently losing the transition.
        #if SMK_AUTO_CONNECTION
        var releasePending = false
        // Release held keys on the transport being left. A live USB host that refuses is
        // usually only busy, so retry next scan, at most smkReleaseMaxRetries times: a host that
        // stops draining the endpoint must not block Bluetooth for ever. An unplugged or
        // suspended one may never accept, so give up at once.
        if let old = smkReleaseTarget(lastSentReport: lastSentReport, lastSentMode: lastSentMode,
                                      mode: currentMode) {
            let accepted = router.send(HIDReport(), mode: old)
            releasePending = smkReleaseShouldRetry(accepted: accepted, releaseMode: old,
                                                   usbMounted: smkUsbMounted(),
                                                   usbSuspended: smkUsbSuspended(),
                                                   retries: releaseRetries)
            if !releasePending { lastSentReport = HIDReport() }
        }
        releaseRetries = releasePending ? releaseRetries + 1 : 0
        #else
        let releasePending = false
        #endif
        if !releasePending && (report != lastSentReport || currentMode != lastSentMode) {
            if router.send(report, mode: currentMode) {
                lastSentReport = report
                lastSentMode = currentMode
                #if SMK_LATENCY_TRACE
                smkLatencyStats.reportSent(nowUs: smk_now_us(), scanStartUs: t0)
                #endif
            }
        }

        #if SMK_LATENCY_TRACE
        smkLatencyStats.scanFinished(raw: rawScan, clean: cleanScan,
                                     sendPending: report != lastSentReport || currentMode != lastSentMode)
        #endif

        #if SMK_IDLE_SCAN
        let nowTick = smkNowTick()
        smkBleIdleLatencyRetry(nowTick: nowTick)
        if idleTickReached(now: nowTick, deadline: nextBatteryPollTick) {
            pollBatteryLevel()
            nextBatteryPollTick = nowTick &+ smkFreeRtosTicks(ms: smkBatteryPollActiveMs)
        }
        // Activity: any contact (raw or debounced, so a release still being
        // debounced counts), a macro, a key transition, or a report the
        // transport has not accepted yet. Idle is only entered with nothing
        // down and the empty report already sent, so no key can stick, and
        // the debouncer (all counters 0 then) can be skipped while idle.
        let activity = rawScan.any || cleanScan.any || macroPlayer.isActive
            || !result.transitions.isEmpty || report != lastSentReport
            || lastSentReport != HIDReport() || currentMode != lastSentMode
        if idle.update(activity: activity, nowTick: nowTick) == .enteredIdle {
            smkOnEnteredIdle()
        }
        #elseif SMK_TARGET_ESP32C6
        scansSinceLastBatteryPoll += 1
        if scansSinceLastBatteryPoll >= batteryPollIntervalScans {
            scansSinceLastBatteryPoll = 0
            pollBatteryLevel()
        }
        #endif

        #if SMK_LATENCY_TRACE
        if smkLatencyStats.shouldFlush(nowUs: smk_now_us(), anyKeyDown: cleanScan.any) {
            var line = InlineArray<128, UInt8>(repeating: 0)
            _ = smkLatencyStats.format(into: &line)
            line.span.withUnsafeBufferPointer { kb_log(UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: CChar.self)) }
        }
        #endif

        smk_scan_idle()
    }
}
