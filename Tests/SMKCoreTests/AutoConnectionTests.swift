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
    #expect(smkReleaseShouldRetry(accepted: false, releaseMode: .wired, usbMounted: true, usbSuspended: false))
    // Unplugged or suspended: the endpoint may never become ready.
    #expect(!smkReleaseShouldRetry(accepted: false, releaseMode: .wired, usbMounted: false, usbSuspended: false))
    #expect(!smkReleaseShouldRetry(accepted: false, releaseMode: .wired, usbMounted: true, usbSuspended: true))
    // Bluetooth is never retried.
    #expect(!smkReleaseShouldRetry(accepted: false, releaseMode: .bluetooth, usbMounted: true, usbSuspended: false))
    #expect(!smkReleaseShouldRetry(accepted: true, releaseMode: .wired, usbMounted: true, usbSuspended: false))
}

@Test func releaseIsNotAskedForAgainOnceCleared() {
    // Once the loop clears lastSentReport (release accepted, or given up on),
    // the next scan, still with the old lastSentMode, asks for nothing.
    #expect(smkReleaseTarget(lastSentReport: HIDReport(), lastSentMode: .wired, mode: .bluetooth) == nil)
}
