import Testing
@testable import SMKCore

private func text(_ t: inout LatencyTrace) -> String {
    var line = InlineArray<128, UInt8>(repeating: 0)
    let n = t.format(into: &line)
    var bytes: [UInt8] = []
    for i in 0..<n { bytes.append(line[i]) }
    #expect(line[n] == 0)
    return String(decoding: bytes, as: UTF8.self)
}

@Test func periodStatsAcrossClockWrap() {
    var t = LatencyTrace()
    t.scanStarted(nowUs: 0xFFFF_FE00)
    t.scanStarted(nowUs: 0xFFFF_FE00 &+ 1000)
    t.scanStarted(nowUs: 0xFFFF_FE00 &+ 2040)
    #expect(t.period.n == 2)
    #expect(t.period.minV == 1000)
    #expect(t.period.maxV == 1040)
    #expect(t.late == 0)
}

@Test func latePeriodsAreCounted() {
    var t = LatencyTrace()
    t.scanStarted(nowUs: 0)
    t.scanStarted(nowUs: 1600)      // > 1.5 periods
    t.scanStarted(nowUs: 2600)
    #expect(t.late == 1)
}

@Test func pressLatencyUsesFirstEdgeAndClearsAfterSend() {
    var t = LatencyTrace()
    t.rawEdgeSeen(nowUs: 100)
    t.rawEdgeSeen(nowUs: 900)       // idempotent until sent
    t.reportSent(nowUs: 1300, scanStartUs: 1100)
    #expect(t.pressA.minV == 200)
    #expect(t.pressB.minV == 1200)
    t.reportSent(nowUs: 5000, scanStartUs: 4900)   // no edge pending: ignored
    #expect(t.pressA.n == 1)
    t.rawEdgeSeen(nowUs: 6000)
    t.reportSent(nowUs: 6300, scanStartUs: 6100)
    #expect(t.pressB.n == 2)
    #expect(t.pressB.minV == 300)
}

@Test func noFlushWhileAKeyIsDownAndFlushCadenceIsOneSecond() {
    var t = LatencyTrace()
    let armed = t.shouldFlush(nowUs: 0, anyKeyDown: false)       // arms
    #expect(!armed)
    t.rawEdgeSeen(nowUs: 10); t.reportSent(nowUs: 20, scanStartUs: 10)
    let early = t.shouldFlush(nowUs: 500_000, anyKeyDown: false)  // < 1 s
    #expect(!early)
    let down = t.shouldFlush(nowUs: 2_000_000, anyKeyDown: true)  // key down
    #expect(!down)
    let due = t.shouldFlush(nowUs: 2_000_000, anyKeyDown: false)
    #expect(due)
    _ = text(&t)
    let again = t.shouldFlush(nowUs: 4_000_000, anyKeyDown: false) // nothing recorded since
    #expect(!again)
}

@Test func formatGoldenString() {
    var t = LatencyTrace()
    t.scanStarted(nowUs: 0)
    t.scanStarted(nowUs: 998)
    t.scanStarted(nowUs: 998 + 1002)
    t.rawEdgeSeen(nowUs: 0)
    t.reportSent(nowUs: 1190, scanStartUs: 978)
    #expect(text(&t) == "[SMK] trace period us min/avg/max=998/1000/1002 late=0 | press A=212/212/212 B=1190/1190/1190 n=1")
}

@Test func formatClearsStatistics() {
    var t = LatencyTrace()
    t.rawEdgeSeen(nowUs: 0); t.reportSent(nowUs: 5, scanStartUs: 0)
    _ = text(&t)
    #expect(text(&t) == "[SMK] trace period us min/avg/max=0/0/0 late=0 | press A=0/0/0 B=0/0/0 n=0")
}

private func pressedSet(_ down: [Int]) -> KeyBitset {
    var b = KeyBitset()
    for i in down { b[i] = true }
    return b
}

@Test func rejectedGlitchDoesNotArmTheNextPress() {
    var t = LatencyTrace()
    // Raw blip on key 3, rejected by the debouncer: raw back to clean, no send.
    t.observeScan(raw: pressedSet([3]), clean: pressedSet([]), nowUs: 100)
    t.scanFinished(raw: pressedSet([3]), clean: pressedSet([]), sendPending: false)
    t.observeScan(raw: pressedSet([]), clean: pressedSet([]), nowUs: 200)
    t.scanFinished(raw: pressedSet([]), clean: pressedSet([]), sendPending: false)
    // A real press much later: the edge must be the later one.
    t.observeScan(raw: pressedSet([5]), clean: pressedSet([]), nowUs: 50_000)
    t.scanFinished(raw: pressedSet([5]), clean: pressedSet([]), sendPending: false)
    t.reportSent(nowUs: 51_000, scanStartUs: 50_900)
    #expect(t.pressB.n == 1)
    #expect(t.pressB.maxV == 1_000)
}

@Test func releaseTransitionNeverArms() {
    var t = LatencyTrace()
    t.observeScan(raw: pressedSet([]), clean: pressedSet([2]), nowUs: 100)   // key lifted, still debouncing
    t.reportSent(nowUs: 900, scanStartUs: 800)
    #expect(t.pressA.n == 0)
}

@Test func completedPressIsRecordedNotDisarmedFirst() {
    var t = LatencyTrace()
    t.observeScan(raw: pressedSet([1]), clean: pressedSet([]), nowUs: 0)
    // Debounce completes: raw == clean on the scan that sends.
    t.observeScan(raw: pressedSet([1]), clean: pressedSet([1]), nowUs: 1_000)
    t.reportSent(nowUs: 1_200, scanStartUs: 1_000)
    t.scanFinished(raw: pressedSet([1]), clean: pressedSet([1]), sendPending: false)
    #expect(t.pressB.n == 1)
    #expect(t.pressB.maxV == 1_200)
}

@Test func refusedSendKeepsTheEdgeArmed() {
    var t = LatencyTrace()
    t.observeScan(raw: pressedSet([1]), clean: pressedSet([]), nowUs: 0)
    t.scanFinished(raw: pressedSet([1]), clean: pressedSet([1]), sendPending: true)
    t.reportSent(nowUs: 2_000, scanStartUs: 1_900)
    #expect(t.pressB.maxV == 2_000)
}
