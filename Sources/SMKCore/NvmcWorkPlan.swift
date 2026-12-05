// How one nRF52840 NVMC erase or program run splits into short work steps.
// Pure arithmetic with no hardware access, host-tested
// (Tests/SMKCoreTests/NvmcWorkPlanTests.swift). The nrf52840 backend
// (ports/nrf52840/FlashBackend.swift) executes one step at a time, either back
// to back from the main loop (direct path) or one per MPSL timeslot.
// Design: docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md 4.4.4.
//
// A step is the unit of CPU stall: the core halts on its own flash fetches
// while the NVMC works, so every step is kept to about 1 ms or less.
//
// Listed only in ports/nrf52840/CMakeLists.txt (the third exception to the
// "six lists" rule, same as FlashKeymapStore.swift); Package.swift globs it.

/// One partial-erase pulse, in ms. nrfx's rule for the 52840: the pulses on a
/// page must add up to `smkNvmcPageEraseMs` before the page counts as erased.
let smkNvmcPartialEraseStepMs = 1
let smkNvmcPageEraseMs = 85
/// 16 words x 41 us (the product-specification worst case) = 656 us per step.
let smkNvmcWordsPerStep = 16

enum NvmcStep: Equatable {
    /// One `smkNvmcPartialEraseStepMs` pulse on the page that starts at this
    /// byte offset within the region.
    case erasePulse(pageOffset: Int)
    /// Program `count` consecutive words starting at word index `firstWord`
    /// (relative to the start of the data being programmed).
    case writeWords(firstWord: Int, count: Int)
}

struct NvmcWorkPlan: Equatable {
    enum Kind: Equatable { case erase, program }

    let kind: Kind
    /// erase: byte offset of the first page. program: unused (0).
    let firstOffset: Int
    /// erase: page size. program: unused (0).
    let pageSize: Int
    /// erase: page count. program: word count.
    let unitCount: Int

    static func erase(firstOffset: Int, pageCount: Int, pageSize: Int) -> NvmcWorkPlan {
        NvmcWorkPlan(kind: .erase, firstOffset: firstOffset, pageSize: pageSize, unitCount: max(0, pageCount))
    }

    static func program(wordCount: Int) -> NvmcWorkPlan {
        NvmcWorkPlan(kind: .program, firstOffset: 0, pageSize: 0, unitCount: max(0, wordCount))
    }

    private var pulsesPerPage: Int { smkNvmcPageEraseMs / smkNvmcPartialEraseStepMs }

    /// Total number of steps; step indices run 0..<stepCount.
    var stepCount: Int {
        switch kind {
        case .erase: return unitCount * pulsesPerPage
        case .program: return (unitCount + smkNvmcWordsPerStep - 1) / smkNvmcWordsPerStep
        }
    }

    /// The step at `index`. A pure function of the index, so a runtime cursor
    /// is a single integer. Out-of-range indices return nil.
    func step(at index: Int) -> NvmcStep? {
        guard index >= 0, index < stepCount else { return nil }
        switch kind {
        case .erase:
            return .erasePulse(pageOffset: firstOffset + (index / pulsesPerPage) * pageSize)
        case .program:
            let first = index * smkNvmcWordsPerStep
            return .writeWords(firstWord: first, count: min(smkNvmcWordsPerStep, unitCount - first))
        }
    }
}
