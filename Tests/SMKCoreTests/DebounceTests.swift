import Testing
@testable import SMKCore

@Test func debounceRequiresFiveConsecutiveSamplesToFlip() {
    var matrix = DebouncedMatrix(totalKeys: 1)
    #expect(bools(matrix.update(rawScan: bits([true])), 1) == [false])
    #expect(bools(matrix.update(rawScan: bits([true])), 1) == [false])
    #expect(bools(matrix.update(rawScan: bits([true])), 1) == [false])
    #expect(bools(matrix.update(rawScan: bits([true])), 1) == [false])
    #expect(bools(matrix.update(rawScan: bits([true])), 1) == [true])
}

@Test func debounceBounceResetsCounter() {
    var matrix = DebouncedMatrix(totalKeys: 1)
    _ = matrix.update(rawScan: bits([true]))
    _ = matrix.update(rawScan: bits([true]))
    _ = matrix.update(rawScan: bits([true]))
    _ = matrix.update(rawScan: bits([false])) // bounces back to the still-stable `false`, resets the counter
    #expect(bools(matrix.update(rawScan: bits([true])), 1) == [false])
    #expect(bools(matrix.update(rawScan: bits([true])), 1) == [false])
    #expect(bools(matrix.update(rawScan: bits([true])), 1) == [false])
    #expect(bools(matrix.update(rawScan: bits([true])), 1) == [false])
    #expect(bools(matrix.update(rawScan: bits([true])), 1) == [true])
}

@Test func debounceAppliesSameThresholdOnRelease() {
    var matrix = DebouncedMatrix(totalKeys: 1)
    for _ in 0..<5 { _ = matrix.update(rawScan: bits([true])) }
    #expect(bools(matrix.update(rawScan: bits([false])), 1) == [true])
    #expect(bools(matrix.update(rawScan: bits([false])), 1) == [true])
    #expect(bools(matrix.update(rawScan: bits([false])), 1) == [true])
    #expect(bools(matrix.update(rawScan: bits([false])), 1) == [true])
    #expect(bools(matrix.update(rawScan: bits([false])), 1) == [false])
}

@Test func debounceTracksKeysIndependently() {
    var matrix = DebouncedMatrix(totalKeys: 2)
    for _ in 0..<5 { _ = matrix.update(rawScan: bits([true, false])) }
    #expect(bools(matrix.update(rawScan: bits([true, false])), 2) == [true, false])
}

@Test func debounceHandlesTheLastPosition() {
    var m = DebouncedMatrix(totalKeys: 256)
    var raw = KeyBitset(); raw[255] = true
    for _ in 0..<4 { #expect(m.update(rawScan: raw)[255] == false) }
    #expect(m.update(rawScan: raw)[255] == true)
}

// MARK: - DebouncePolicy

private func run(_ m: inout DebouncedMatrix, _ raw: [Bool]) -> [Bool] {
    raw.map { bools(m.update(rawScan: bits([$0])), 1)[0] }
}

@Test func eagerReportsPressOnSecondSampleNotFirst() {
    var m = DebouncedMatrix(totalKeys: 1, policy: .eager)
    #expect(run(&m, [true, true]) == [false, true])
}

@Test func eagerRejectsSingleSampleSpike() {
    var m = DebouncedMatrix(totalKeys: 1, policy: .eager)
    #expect(run(&m, [true, false, false, false]) == [false, false, false, false])
}

@Test func onePressSampleReportsOnFirst() {
    var m = DebouncedMatrix(totalKeys: 1, policy: .init(pressSamples: 1, releaseSamples: 5, lockoutSamples: 5))
    #expect(run(&m, [true]) == [true])
}

@Test func eagerReleaseNeedsFiveAfterLockout() {
    var m = DebouncedMatrix(totalKeys: 1, policy: .eager)
    _ = run(&m, [true, true])                      // press reported, lockout 5
    _ = run(&m, [true, true, true, true, true])    // lockout drains
    #expect(run(&m, [false, false, false, false, false]) == [true, true, true, true, false])
}

@Test func bounceInsideLockoutAfterPressDoesNotReleaseIt() {
    var m = DebouncedMatrix(totalKeys: 1, policy: .eager)
    _ = run(&m, [true, true])
    #expect(run(&m, [false, false, false, false, false]) == [true, true, true, true, true])
}

@Test func bounceRightAfterReleaseDoesNotPress() {
    var m = DebouncedMatrix(totalKeys: 1, policy: .eager)
    _ = run(&m, [true, true])
    _ = run(&m, [true, true, true, true, true])
    _ = run(&m, [false, false, false, false, false])           // released, lockout 5
    #expect(run(&m, [true, false, true, false, true]) == [false, false, false, false, false])
}

@Test func pressDuringPostReleaseLockoutIsDeferredNotLost() {
    var m = DebouncedMatrix(totalKeys: 1, policy: .eager)
    _ = run(&m, [true, true])
    _ = run(&m, [true, true, true, true, true])
    _ = run(&m, [false, false, false, false, false])           // release reported
    // 5 lockout samples (key already held again), then 2 agreeing samples.
    #expect(run(&m, [true, true, true, true, true, true, true]) == [false, false, false, false, false, false, true])
}

@Test func tapShorterThanLockoutStillYieldsPressThenRelease() {
    var m = DebouncedMatrix(totalKeys: 1, policy: .eager)
    var out = run(&m, [true, true])                 // press
    out += run(&m, [false, false, false, false, false, false, false, false, false, false, false])
    #expect(out.first(where: { $0 }) != nil)
    #expect(out.last == false)
}

@Test func eagerKeysAreIndependent() {
    var m = DebouncedMatrix(totalKeys: 2, policy: .eager)
    _ = m.update(rawScan: bits([true, false]))
    #expect(bools(m.update(rawScan: bits([true, false])), 2) == [true, false])
    _ = m.update(rawScan: bits([true, true]))
    #expect(bools(m.update(rawScan: bits([true, true])), 2) == [true, true])
}

// The pre-lockout implementation, inlined as the reference model.
private struct ReferenceDebounce {
    var counters = [UInt8](repeating: 0, count: 8)
    var stable = [Bool](repeating: false, count: 8)
    mutating func update(_ raw: [Bool]) -> [Bool] {
        for i in 0..<8 {
            if raw[i] != stable[i] {
                counters[i] += 1
                if counters[i] >= 5 { stable[i] = raw[i]; counters[i] = 0 }
            } else { counters[i] = 0 }
        }
        return stable
    }
}

@Test func symmetricMatchesOldImplementationOverRandomStream() {
    var seed: UInt64 = 0x9E3779B97F4A7C15
    func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 }
    var ref = ReferenceDebounce()
    var m = DebouncedMatrix(totalKeys: 8)
    var raw = [Bool](repeating: false, count: 8)
    for _ in 0..<10_000 {
        // Sticky stream so keys actually flip, with occasional noise.
        for i in 0..<8 where next() % 4 == 0 { raw[i].toggle() }
        #expect(bools(m.update(rawScan: bits(raw)), 8) == ref.update(raw))
    }
}
