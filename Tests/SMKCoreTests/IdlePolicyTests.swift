import Testing
@testable import SMKCore

@Suite struct IdlePolicyTests {
    @Test func staysActiveBeforeThresholdAndEntersIdleExactlyAtIt() {
        var p = IdlePolicy(nowTick: 100, idleAfterTicks: 3000)
        #expect(p.update(activity: false, nowTick: 3099) == .none)
        #expect(!p.isIdle)
        #expect(p.update(activity: false, nowTick: 3100) == .enteredIdle)
        #expect(p.isIdle)
    }

    @Test func activityWhileIdleLeavesIdleOnce() {
        var p = IdlePolicy(nowTick: 0, idleAfterTicks: 10)
        #expect(p.update(activity: false, nowTick: 10) == .enteredIdle)
        #expect(p.update(activity: true, nowTick: 11) == .leftIdle)
        #expect(!p.isIdle)
        #expect(p.update(activity: true, nowTick: 12) == .none)
    }

    @Test func activityResetsTheTimer() {
        var p = IdlePolicy(nowTick: 0, idleAfterTicks: 10)
        #expect(p.update(activity: true, nowTick: 8) == .none)
        #expect(p.update(activity: false, nowTick: 17) == .none)
        #expect(p.update(activity: false, nowTick: 18) == .enteredIdle)
    }

    @Test func zeroThresholdNeverIdles() {
        var p = IdlePolicy(nowTick: 0, idleAfterTicks: 0)
        #expect(p.update(activity: false, nowTick: 1_000_000) == .none)
        #expect(!p.isIdle)
    }

    @Test func tickCounterWrapIsHandled() {
        var p = IdlePolicy(nowTick: UInt32.max - 5, idleAfterTicks: 16)
        #expect(p.update(activity: false, nowTick: 9) == .none)   // 15 ticks elapsed
        #expect(p.update(activity: false, nowTick: 10) == .enteredIdle) // 16
    }

    @Test func noActivityAfterEnteringIdleIsNone() {
        var p = IdlePolicy(nowTick: 0, idleAfterTicks: 5)
        #expect(p.update(activity: false, nowTick: 5) == .enteredIdle)
        #expect(p.update(activity: false, nowTick: 6) == .none)
        #expect(p.update(activity: false, nowTick: 500) == .none)
        #expect(p.isIdle)
    }

    @Test func deadlineHelpersAreWrapSafe() {
        #expect(idleTickReached(now: 100, deadline: 100))
        #expect(!idleTickReached(now: 99, deadline: 100))
        #expect(idleTickReached(now: 5, deadline: UInt32.max - 5))
        #expect(!idleTickReached(now: UInt32.max - 5, deadline: 5))
        #expect(idleTicksUntil(now: UInt32.max - 5, deadline: 5) == 11)
        #expect(idleTicksUntil(now: 7, deadline: 5) == 0)
    }
}
