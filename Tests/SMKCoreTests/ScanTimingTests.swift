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
    // supervision timeout (10 ms units) > 2 * (1 + latency) * max interval (1.25 ms units).
    // Split into typed steps: as one expression inside #expect, the CI runner's Swift
    // gave up type-checking it ("unable to type-check this expression in reasonable time").
    let supervisionMs: Int = Int(smkBleSupervisionTimeout) * 10
    let eventsBeforeTimeout: Int = 2 * (1 + Int(smkBleConnLatency))
    let requiredMs: Int = eventsBeforeTimeout * Int(smkBleConnItvlMax) * 125 / 100
    #expect(supervisionMs > requiredMs)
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

@Test func creditMsOneTickIsOne() {
    // 64 MHz, ISR a few cycles late: one ms, remainder kept.
    let r = smkCreditMs(now: 64_005, last: 0, cyclesPerMs: 64_000)
    #expect(r.ms == 1)
    #expect(r.last == 64_000)
    #expect(smkCreditMs(now: 128_003, last: r.last, cyclesPerMs: 64_000).ms == 1)
}

@Test func creditMsAfterLongStallEqualsElapsed() {
    // A 300 ms flash erase: SysTick fires once, the clock catches up fully.
    let cpm: UInt32 = 96_000
    let now: UInt32 = 300 * cpm + 777
    let r = smkCreditMs(now: now, last: 0, cyclesPerMs: cpm)
    #expect(r.ms == 300)
    #expect(r.last == 300 * cpm)
    // Nothing is credited twice by a second call at the same instant.
    #expect(smkCreditMs(now: now, last: r.last, cyclesPerMs: cpm).ms == 0)
}

@Test func creditMsEarlyInterruptCreditsNothing() {
    #expect(smkCreditMs(now: 63_990, last: 0, cyclesPerMs: 64_000).ms == 0)
}

@Test func creditMsSurvivesCounterWrap() {
    let cpm: UInt32 = 64_000
    let last = UInt32.max - 10_000
    let now = last &+ 5 * cpm + 12   // wrapped past zero
    let r = smkCreditMs(now: now, last: last, cyclesPerMs: cpm)
    #expect(r.ms == 5)
    #expect(r.last == last &+ 5 * cpm)
}

@Test func microsAreMonotonicAcrossAStallAndItsCredit() {
    let cpm: UInt32 = 96_000, mhz: UInt32 = 96
    var ms: UInt32 = 0, last: UInt32 = 0
    var prev: UInt32 = 0
    var cyc: UInt32 = UInt32.max - 2_000_000   // start near the wrap
    last = cyc
    // Step in odd increments, crediting only at irregular points (a delayed ISR).
    for i in 0..<5000 {
        cyc = cyc &+ 7_919
        let us = smkMicros(ms: ms, now: cyc, last: last, mhz: mhz)
        #expect(us >= prev)
        prev = us
        if i % 37 == 0 || i == 4000 {
            let c = smkCreditMs(now: cyc, last: last, cyclesPerMs: cpm)
            ms &+= c.ms
            last = c.last
            // Crediting must not change the reading.
            #expect(smkMicros(ms: ms, now: cyc, last: last, mhz: mhz) == us)
        }
    }
    #expect(smkMillis(ms: ms, now: cyc, last: last, cyclesPerMs: cpm) == (5000 * 7_919) / cpm)
}
