import Testing
@testable import SMKCore

@Suite("NVMC work plan")
struct NvmcWorkPlanTests {
    @Test func erasePageIsEightyFiveOneMsPulses() {
        let plan = NvmcWorkPlan.erase(firstOffset: 0x1000, pageCount: 1, pageSize: 4096)
        #expect(plan.stepCount == 85)
        for i in 0..<85 { #expect(plan.step(at: i) == .erasePulse(pageOffset: 0x1000)) }
        #expect(plan.step(at: 85) == nil)
        #expect(smkNvmcPartialEraseStepMs * plan.stepCount == smkNvmcPageEraseMs)
    }

    @Test func eraseRunWalksPagesInOrder() {
        let plan = NvmcWorkPlan.erase(firstOffset: 0x2000, pageCount: 3, pageSize: 4096)
        #expect(plan.stepCount == 255)
        #expect(plan.step(at: 0) == .erasePulse(pageOffset: 0x2000))
        #expect(plan.step(at: 84) == .erasePulse(pageOffset: 0x2000))
        #expect(plan.step(at: 85) == .erasePulse(pageOffset: 0x3000))
        #expect(plan.step(at: 254) == .erasePulse(pageOffset: 0x4000))
        #expect(plan.step(at: 255) == nil)
    }

    @Test func programSplitsIntoSixteenWordSlices() {
        let plan = NvmcWorkPlan.program(wordCount: 40)
        #expect(plan.stepCount == 3)
        #expect(plan.step(at: 0) == .writeWords(firstWord: 0, count: 16))
        #expect(plan.step(at: 1) == .writeWords(firstWord: 16, count: 16))
        #expect(plan.step(at: 2) == .writeWords(firstWord: 32, count: 8))
        #expect(plan.step(at: 3) == nil)
    }

    @Test func programSlicesCoverEveryWordExactlyOnce() {
        for words in [1, 15, 16, 17, 32, 33, 1024] {
            let plan = NvmcWorkPlan.program(wordCount: words)
            var next = 0
            var i = 0
            while let s = plan.step(at: i) {
                guard case let .writeWords(first, count) = s else { Issue.record("not a write step"); return }
                #expect(first == next)
                #expect(count >= 1 && count <= smkNvmcWordsPerStep)
                next += count
                i += 1
            }
            #expect(next == words)
        }
    }

    @Test func emptyAndNegativeRunsHaveNoSteps() {
        #expect(NvmcWorkPlan.program(wordCount: 0).stepCount == 0)
        #expect(NvmcWorkPlan.program(wordCount: -3).stepCount == 0)
        #expect(NvmcWorkPlan.erase(firstOffset: 0, pageCount: 0, pageSize: 4096).stepCount == 0)
        #expect(NvmcWorkPlan.program(wordCount: 4).step(at: -1) == nil)
    }

    @Test func fullFrameCommitStaysUnderOneSecondOfSteps() {
        // A 4 KB frame: 1 page erase + 1024 words. Steps at 2 ms per slot.
        let erase = NvmcWorkPlan.erase(firstOffset: 0, pageCount: 1, pageSize: 4096)
        let program = NvmcWorkPlan.program(wordCount: 1024)
        #expect((erase.stepCount + program.stepCount) * 2 < 1000)
    }
}
