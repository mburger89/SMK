import Testing
@testable import SMKCore

final class RecordingTransport: HIDTransport {
    var sentFirstKeys: [UInt8] = []
    var accepts = true
    func send(_ report: borrowing HIDReport) -> Bool {
        sentFirstKeys.append(report.keys[0])
        return accepts
    }
}

@Suite struct TransportRouterTests {
    private func report(_ key: UInt8) -> HIDReport {
        var r = HIDReport()
        r.addKey(key)
        return r
    }

    @Test func routesByMode() {
        let ble = RecordingTransport()
        let wired = RecordingTransport()
        let router = TransportRouter(ble: ble, wired: wired)

        #expect(router.send(report(4), mode: .bluetooth))
        #expect(ble.sentFirstKeys == [4])
        #expect(wired.sentFirstKeys.isEmpty)

        #expect(router.send(report(5), mode: .wired))
        #expect(ble.sentFirstKeys == [4])
        #expect(wired.sentFirstKeys == [5])
    }

    @Test func missingTransportIsANoOp() {
        let wired = RecordingTransport()
        let router = TransportRouter(ble: nil, wired: wired)

        // No transport selected: nothing to retry, so it reports success.
        #expect(router.send(report(4), mode: .bluetooth))
        #expect(wired.sentFirstKeys.isEmpty)
    }

    @Test func busyTransportReportsFailureSoTheCallerRetries() {
        let wired = RecordingTransport()
        wired.accepts = false
        let router = TransportRouter(ble: nil, wired: wired)
        #expect(!router.send(report(4), mode: .wired))
    }
}
