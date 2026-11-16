import Testing
@testable import SMKCore

@Test func smkScansRoundsUpAndNeverZero() {
    #expect(smkScans(forMs: 1, periodUs: 1000) == 1)
    #expect(smkScans(forMs: 0, periodUs: 1000) == 1)
    #expect(smkScans(forMs: 1000, periodUs: 1000) == 1000)
    #expect(smkScans(forMs: 20_000, periodUs: 1000) == 20_000)
}

@Test func smkScansAtTheLegacyTenMsPeriodMatchesToday() {
    // Default ESP32-C6: reset hold 100 scans, battery poll 2000 scans.
    #expect(smkScans(forMs: smkFactoryResetHoldMs, periodUs: 10_000) == 100)
    #expect(smkScans(forMs: smkBatteryPollIntervalMs, periodUs: 10_000) == 2000)
    #expect(smkScans(forMs: 1, periodUs: 10_000) == 1)
}

@Test func hostBuildScansAtOneMs() {
    #expect(smkScanPeriodUs == 1000)
    #expect(smkScanPeriodMs == 1)
    #expect(smkScanIsFast)
}

@Test func bleConnParametersAreConsistent() {
    // supervision timeout (10 ms units) > 2 * (1 + latency) * max interval (1.25 ms units)
    #expect(Int(smkBleSupervisionTimeout) * 10 > 2 * (1 + Int(smkBleConnLatency)) * Int(smkBleConnItvlMax) * 125 / 100)
    #expect(smkBleConnItvlMin <= smkBleConnItvlMax)
}

@Test func pacerReturnsExactRemainder() {
    var p = ScanPacer(periodUs: 1000, now: 5000)
    #expect(p.remainingUs(now: 5000) == 1000)
    #expect(p.remainingUs(now: 5400) == 600)
    #expect(p.remainingUs(now: 6000) == 0)
    #expect(p.remainingUs(now: 6000) == 1000)   // next deadline 7000
}

@Test func pacerSurvivesClockWrap() {
    var p = ScanPacer(periodUs: 1000, now: 0xFFFF_FF00)   // deadline wraps to 0x2E8
    #expect(p.remainingUs(now: 0xFFFF_FF00) == 1000)
    #expect(p.remainingUs(now: 0x0000_0100) == 0x2E8 - 0x100)
    #expect(p.remainingUs(now: 0x0000_02E8) == 0)
}

@Test func pacerKeepsRateWhenSlightlyLate() {
    var p = ScanPacer(periodUs: 1000, now: 0)
    #expect(p.remainingUs(now: 1300) == 0)      // late by 300 (< half): deadline moves to 2000
    #expect(p.remainingUs(now: 1300) == 700)
}

@Test func pacerResyncsWhenLateByHalfAPeriodOrMore() {
    var p = ScanPacer(periodUs: 1000, now: 0)
    #expect(p.remainingUs(now: 1500) == 0)      // late by 500: resync, deadline = 2500
    #expect(p.remainingUs(now: 1500) == 1000)
}

@Test func pacerNeverBurstsAfterAStall() {
    var p = ScanPacer(periodUs: 1000, now: 0)
    #expect(p.remainingUs(now: 50_000) == 0)    // one immediate scan
    #expect(p.remainingUs(now: 50_000) == 1000) // then normal spacing, not 49 catch-up scans
}

private func connLine(_ itvl: UInt16, _ lat: UInt16) -> String {
    var line = InlineArray<48, UInt8>(repeating: 0)
    let n = formatBleConnLine(interval: itvl, latency: lat, into: &line)
    var bytes: [UInt8] = []
    for i in 0..<n { bytes.append(line[i]) }
    #expect(line[n] == 0)
    return String(decoding: bytes, as: UTF8.self)
}

@Test func bleConnLineFormatsIntervalInMilliseconds() {
    #expect(connLine(6, 4) == "BLE conn: itvl=7.50 ms lat=4")
    #expect(connLine(12, 0) == "BLE conn: itvl=15.00 ms lat=0")
    #expect(connLine(9, 4) == "BLE conn: itvl=11.25 ms lat=4")
    #expect(connLine(2, 0) == "BLE conn: itvl=2.50 ms lat=0")
    #expect(connLine(0, 0) == "BLE conn: itvl=0.00 ms lat=0")
}
