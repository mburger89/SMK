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

@Test func releaseIsAskedForOnlyOnce() {
    // After the loop sends the release it records lastSentReport = HIDReport(),
    // so the next scan, still on the new mode with the old lastSentMode, asks for nothing.
    #expect(smkReleaseTarget(lastSentReport: HIDReport(), lastSentMode: .wired, mode: .bluetooth) == nil)
}
