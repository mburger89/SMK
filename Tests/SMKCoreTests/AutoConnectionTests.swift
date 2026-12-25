import Testing
@testable import SMKCore

@Test func mountedHostUsesUsb() {
    #expect(AutoConnection().mode(usbMounted: true, usbSuspended: false) == .wired)
}

@Test func chargerStaysOnBluetooth() {
    let a = AutoConnection()
    #expect(a.mode(usbMounted: false, usbSuspended: false) == .bluetooth)
    #expect(a.mode(usbMounted: false, usbSuspended: true) == .bluetooth)
}

@Test func suspendedHostUsesBluetooth() {
    let a = AutoConnection()
    #expect(a.mode(usbMounted: true, usbSuspended: true) == .bluetooth)
    #expect(a.mode(usbMounted: true, usbSuspended: false) == .wired)
}

@Test func pinSurvivesUsbChanges() {
    var a = AutoConnection()
    a.pin(.bluetooth)
    #expect(a.mode(usbMounted: true, usbSuspended: false) == .bluetooth)
    a.pin(.wired)
    #expect(a.mode(usbMounted: false, usbSuspended: false) == .wired)
}

@Test func releaseGoesToTheOldTransportWhenAKeyWasDown() {
    var held = HIDReport()
    held.addKey(0x04)
    #expect(smkReleaseTarget(lastSentReport: held, lastSentMode: .bluetooth, mode: .wired) == .bluetooth)
    #expect(smkReleaseTarget(lastSentReport: held, lastSentMode: .wired, mode: .wired) == nil)
    #expect(smkReleaseTarget(lastSentReport: HIDReport(), lastSentMode: .bluetooth, mode: .wired) == nil)
}

@Test func refusedReleaseIsRetriedOnlyWhileTheUsbHostIsLive() {
    // Refused by a live USB host: its endpoint is just busy, ask again next scan.
    #expect(smkReleaseShouldRetry(accepted: false, releaseMode: .wired, usbMounted: true, usbSuspended: false, retries: 0))
    // Unplugged or suspended: the endpoint may never become ready.
    #expect(!smkReleaseShouldRetry(accepted: false, releaseMode: .wired, usbMounted: false, usbSuspended: false, retries: 0))
    #expect(!smkReleaseShouldRetry(accepted: false, releaseMode: .wired, usbMounted: true, usbSuspended: true, retries: 0))
    // Bluetooth is never retried.
    #expect(!smkReleaseShouldRetry(accepted: false, releaseMode: .bluetooth, usbMounted: true, usbSuspended: false, retries: 0))
    #expect(!smkReleaseShouldRetry(accepted: true, releaseMode: .wired, usbMounted: true, usbSuspended: false, retries: 0))
}

@Test func refusedReleaseIsGivenUpAtTheRetryBound() {
    // A live host that stops draining its endpoint must not block the other transport for ever.
    func retry(after retries: Int) -> Bool {
        smkReleaseShouldRetry(accepted: false, releaseMode: .wired, usbMounted: true,
                              usbSuspended: false, retries: retries)
    }
    #expect(smkReleaseMaxRetries == 50)
    #expect(retry(after: smkReleaseMaxRetries - 1))
    #expect(!retry(after: smkReleaseMaxRetries))
    #expect(!retry(after: smkReleaseMaxRetries + 1))
}

@Test func releaseIsNotAskedForAgainOnceCleared() {
    // Once the loop clears lastSentReport (release accepted, or given up on),
    // the next scan, still with the old lastSentMode, asks for nothing.
    #expect(smkReleaseTarget(lastSentReport: HIDReport(), lastSentMode: .wired, mode: .bluetooth) == nil)
}
