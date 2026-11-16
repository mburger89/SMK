import Testing
@testable import SMKCore

final class RecordingTransport: HIDTransport {
    var sentFirstKeys: [UInt8] = []
    func send(_ report: borrowing HIDReport) {
        sentFirstKeys.append(report.keys[0])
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

        router.send(report(4), mode: .bluetooth)
        #expect(ble.sentFirstKeys == [4])
        #expect(wired.sentFirstKeys.isEmpty)

        router.send(report(5), mode: .wired)
        #expect(ble.sentFirstKeys == [4])
        #expect(wired.sentFirstKeys == [5])
    }

    @Test func missingTransportIsANoOp() {
        let wired = RecordingTransport()
        let router = TransportRouter(ble: nil, wired: wired)

        router.send(report(4), mode: .bluetooth)
        #expect(wired.sentFirstKeys.isEmpty)
    }
}
