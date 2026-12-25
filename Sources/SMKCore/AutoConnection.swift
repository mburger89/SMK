/// Automatic transport choice for boards with both USB and Bluetooth (the RM2 boards).
struct AutoConnection {
    private(set) var pinned: ConnectionMode? = nil

    /// The pin if set; else `.wired` when mounted and not suspended, else `.bluetooth`.
    func mode(usbMounted: Bool, usbSuspended: Bool) -> ConnectionMode {
        if let pinned { return pinned }
        return usbMounted && !usbSuspended ? .wired : .bluetooth
    }

    /// toggle_conn: hold `mode` until power-off.
    mutating func pin(_ mode: ConnectionMode) {
        pinned = mode
    }
}

/// The transport that must get one all-keys-up report before anything is sent on `mode`:
/// `lastSentMode` when the mode changed and the last report sent there was not empty, else nil.
func smkReleaseTarget(lastSentReport: HIDReport, lastSentMode: ConnectionMode,
                      mode: ConnectionMode) -> ConnectionMode? {
    if mode == lastSentMode || lastSentReport == HIDReport() { return nil }
    return lastSentMode
}

/// How many scans a refused release is offered again before it is given up on.
let smkReleaseMaxRetries = 50

/// Whether a refused release report must be offered again on the next scan: only a USB host
/// that is still live, where the refusal means a busy endpoint. Bluetooth is never retried:
/// that transport queues (or drops on purpose) and never refuses meaningfully. `retries` is
/// how often this release was already offered again; at `smkReleaseMaxRetries` it is given
/// up, since a live host may also stop draining its endpoint for good.
func smkReleaseShouldRetry(accepted: Bool, releaseMode: ConnectionMode,
                           usbMounted: Bool, usbSuspended: Bool, retries: Int) -> Bool {
    !accepted && releaseMode == .wired && usbMounted && !usbSuspended
        && retries < smkReleaseMaxRetries
}
