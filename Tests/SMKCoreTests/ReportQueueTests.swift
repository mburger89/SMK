import Testing
@testable import SMKCore

private func rep(_ key: UInt8, mod: UInt8 = 0) -> HIDReport {
    var r = HIDReport(); r.modifier = mod; r.addKey(key); return r
}

@Test func reportQueueIsFIFO() {
    var q = ReportQueue()
    q.push(rep(4)); q.push(rep(5)); q.push(rep(0))
    #expect(q.pop() == rep(4))
    #expect(q.pop() == rep(5))
    #expect(q.pop() == rep(0))
    #expect(q.pop() == nil)
    #expect(q.isEmpty)
}

@Test func reportQueuePopOnEmptyIsNil() {
    var q = ReportQueue()
    #expect(q.pop() == nil)
}

@Test func reportQueueOverflowDropsOldestKeepsNewest() {
    var q = ReportQueue()
    for k in 1...10 { q.push(rep(UInt8(k))) }       // 10 into capacity 8
    #expect(q.count == 8)
    #expect(q.pop() == rep(3))                       // 1, 2 dropped
    var last: HIDReport?
    while let r = q.pop() { last = r }
    #expect(last == rep(10))
}

@Test func releaseToEmptyIsNeverTheDroppedOne() {
    var q = ReportQueue()
    for k in 1...8 { q.push(rep(UInt8(k))) }
    q.push(HIDReport())                              // newest: release-to-empty
    var last: HIDReport?
    while let r = q.pop() { last = r }
    #expect(last == HIDReport())
}

@Test func reportQueueWrapsAroundManyTimes() {
    var q = ReportQueue()
    for k in 0..<100 {
        q.push(rep(UInt8(k)))
        #expect(q.pop() == rep(UInt8(k)))
    }
    #expect(q.isEmpty)
}
