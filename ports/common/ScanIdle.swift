// Scan-loop pacing for every ARM port: one cooperative service pass
// (smk_platform_poll: USB, BLE transport, ...) and then a spin until the
// real scan period has elapsed on the port's microsecond clock (smk_now_us).
// Replaces the per-port `vTaskDelay` busy loops, whose duration depended on
// wait states, interrupt load and clock. Spinning (not WFI) is deliberate:
// these ports are USB-powered; WFI between scans is a follow-up.
//
// Safe to call before the first scan: the pacer is created lazily, so the
// boot-time factory-reset hold loop can use it too.

private var smkScanPacer = ScanPacer(periodUs: smkScanPeriodUs, now: 0)
private var smkScanPacerStarted = false

@c
func smk_scan_idle() {
    smk_platform_poll()
    if !smkScanPacerStarted {
        smkScanPacer = ScanPacer(periodUs: smkScanPeriodUs, now: smk_now_us())
        smkScanPacerStarted = true
    }
    // Spin; tools/poll_functions.txt pins that this loop survives.
    while smkScanPacer.remainingUs(now: smk_now_us()) != 0 { }
}
