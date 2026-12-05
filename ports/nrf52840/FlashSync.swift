// Runs NVMC work steps inside MPSL timeslots (nrf52840dk with MPSL running;
// compiled out on feather_nrf52840, which never starts MPSL). Design:
// docs/superpowers/specs/2026-11-26-flash-keymap-storage-design.md 4.4.4.
//
// While the SoftDevice Controller is up the radio is scheduled by MPSL, and a
// CPU stalled on flash would miss connection events. Each work step (one 1 ms
// partial-erase pulse, or up to 16 word writes) therefore runs inside a 2 ms
// timeslot granted by MPSL (sdk-nrfxlib mpsl/include/mpsl_timeslot.h):
//  * mpsl_glue_init() calls smkFlashSyncInit() right after mpsl_init(), which
//    hands MPSL its 96-byte session context (mpsl_timeslot_session_count_set,
//    legal only while no session is open).
//  * The session is opened once, lazily, and kept: the first request of every
//    op is EARLIEST, NO_GUARANTEE HFCLK, NORMAL priority, 2 ms, 30 ms timeout.
//    (Deviation from the design, which opened and closed per op: after
//    mpsl_timeslot_session_close the context is not documented as reusable
//    straight away, while Nordic's own flash_sync_mpsl keeps its session.)
//  * SIGNAL_START runs at RTC0 priority 0: it executes the next step and, if
//    more remain, returns ACTION_REQUEST with a NORMAL request 2 ms after
//    this slot's start (legal from inside a slot, unlike EARLIEST). After the
//    last step it returns ACTION_END.
//  * BLOCKED / CANCELLED / SESSION_IDLE run from mpsl_low_priority_process in
//    main context and only set flags. The wait loop issues EARLIEST at HIGH
//    priority with the maximum timeout when a slot was refused.
// All state shared between the callback (interrupt level) and the main loop
// lives in one heap block accessed only through swift-mmio registers, so every
// access is volatile.
//
// Why no stray slot can touch NVMC (interleavings of START, the high-priority
// slot interrupt that preempts everything; the low-priority signals, delivered
// only inside mpsl_low_priority_process, i.e. while the thread is in the wait
// loop; and the thread). One CPU, so START runs atomically w.r.t. the thread
// and the thread can be interrupted between any two instructions.
//  * The `phase` word is (generation << 8 | code). START does NVMC work only
//    if code == running and the plan's generation equals the phase generation;
//    otherwise it returns ACTION_END and touches nothing.
//  * The thread publishes an op as: phase = (gen+1, idle); fence; clear flags
//    and write the plan fields and planGen; fence; phase = (gen+1, running).
//    A START that lands before the last store sees idle and ends; one that
//    lands after sees a complete plan. No START ever sees a half-written
//    plan, so a partial erase of page 0 from a stale plan cannot happen.
//  * A request issued from a stale view of `phase` (the thread read "running",
//    START then ran the last step and ended the op, the thread requests) can
//    still leave one EARLIEST slot pending after the op returned. That slot
//    is harmless: its START finds code != running (or, if the next op already
//    started, runs that op's step 0 from a complete plan, which is a legal
//    slot for it). The next op's own first request then returns -EAGAIN
//    ("already pending"), which means exactly that: it is not an error and
//    never sets `rerequest`. The phase is re-read right before every request
//    only to shrink that window; correctness does not depend on it.
//  * Stale idle/rerequest flags (a late SESSION_IDLE of the previous op) are
//    cleared while the phase is not running, before the new op's first
//    request. A real signal for the new op can only arrive after that
//    request. A stale flag that survives is harmless: it only triggers a
//    re-request, which is either -EAGAIN (a slot is pending) or legitimate.
//  * Two return structs: START's (ACTION_REQUEST/END) and one for the
//    low-priority signals that is never written after init and so always says
//    ACTION_NONE (anything else from low priority is an MPSL assert), even if
//    START preempts a low-priority signal half way.
//  * INVALID_RETURN is delivered in the context of the signal that returned the
//    invalid value (mpsl_timeslot.h). Only START ever returns anything but
//    NONE, so it is answered from START's struct with ACTION_END (inside a
//    slot NONE would overstay the slot) and abort is set.
// Separate persistent request structs are used for EARLIEST/NORMAL, EARLIEST/
// HIGH and the in-slot NORMAL one: the header does not say MPSL copies the
// request, so none of them is modified after init.

import Synchronization

@_extern(c, "mpsl_is_initialized")
func mpsl_is_initialized() -> Bool

@_extern(c, "mpsl_timeslot_session_count_set")
func mpsl_timeslot_session_count_set(_ memory: UnsafeMutableRawPointer, _ sessions: UInt8) -> Int32

@_extern(c, "mpsl_timeslot_session_open")
func mpsl_timeslot_session_open(
    _ callback: @convention(c) (UInt8, UInt32) -> UnsafeMutableRawPointer?,
    _ sessionId: UnsafeMutablePointer<UInt8>) -> Int32

@_extern(c, "mpsl_timeslot_session_close")
func mpsl_timeslot_session_close(_ sessionId: UInt8) -> Int32

@_extern(c, "mpsl_timeslot_request")
func mpsl_timeslot_request(_ sessionId: UInt8, _ request: UnsafeRawPointer) -> Int32

// MPSL_TIMESLOT_SIGNAL_* (mpsl_timeslot.h)
private let signalStart: UInt32 = 0
private let signalBlocked: UInt32 = 5
private let signalCancelled: UInt32 = 6
private let signalSessionIdle: UInt32 = 7
private let signalInvalidReturn: UInt32 = 8
// MPSL_TIMESLOT_SIGNAL_ACTION_*
private let actionNone: UInt8 = 0
private let actionEnd: UInt8 = 2
private let actionRequest: UInt8 = 3
// Request fields.
private let hfclkNoGuarantee: UInt8 = 1
private let priorityHigh: UInt8 = 0
private let priorityNormal: UInt8 = 1
private let slotLengthUs: UInt32 = 2000
private let firstSlotTimeoutUs: UInt32 = 30_000
private let timeoutMaxUs: UInt32 = 256_000_000 - 1   // MPSL_TIMESLOT_EARLIEST_TIMEOUT_MAX_US
// Whole-op deadline: a refused or starved op gives up and the store keeps its old keymap.
private let opDeadlineMs: UInt32 = 10_000

// phase code values (low byte of the phase word)
private let phaseIdle: UInt32 = 0
private let phaseRunning: UInt32 = 1
private let phaseDone: UInt32 = 2
private let phaseFailed: UInt32 = 3
private let eagain: Int32 = -35 // -NRF_EAGAIN (nrf_errno.h)

private func phaseWord(_ gen: UInt32, _ code: UInt32) -> UInt32 { (gen << 8) | code }

@RegisterBlock
struct FlashSyncState {
    // The plan, rewritten by the main loop before each op.
    @RegisterBlock(offset: 0x00) var kind: Register<GPIOWord>        // 0 erase, 1 program
    @RegisterBlock(offset: 0x04) var firstOffset: Register<GPIOWord>
    @RegisterBlock(offset: 0x08) var pageSize: Register<GPIOWord>
    @RegisterBlock(offset: 0x0C) var unitCount: Register<GPIOWord>
    @RegisterBlock(offset: 0x10) var dst: Register<GPIOWord>
    @RegisterBlock(offset: 0x14) var src: Register<GPIOWord>
    // Cursor and handshake.
    @RegisterBlock(offset: 0x18) var index: Register<GPIOWord>
    @RegisterBlock(offset: 0x1C) var phase: Register<GPIOWord>       // generation << 8 | code
    @RegisterBlock(offset: 0x20) var abort: Register<GPIOWord>
    @RegisterBlock(offset: 0x24) var rerequest: Register<GPIOWord>
    @RegisterBlock(offset: 0x28) var idle: Register<GPIOWord>
    @RegisterBlock(offset: 0x2C) var busy: Register<GPIOWord>
    @RegisterBlock(offset: 0x30) var sessionOpen: Register<GPIOWord>
    @RegisterBlock(offset: 0x34) var sessionId: Register<GPIOWord>
    @RegisterBlock(offset: 0x38) var planGen: Register<GPIOWord>     // generation the plan belongs to
}

// One heap block, allocated once by smkFlashSyncInit:
//   0x000 session context (96 B)   0x060 FlashSyncState (60 B)
//   0x0A0 EARLIEST/NORMAL request  0x0B0 EARLIEST/HIGH request
//   0x0C0 in-slot NORMAL request   (16 B each)
//   0x0D0 START return parameters  0x0D8 low-priority return parameters (8 B each)
private let blockBytes = 0xE0
private let ctxOffset = 0x00
private let stateOffset = 0x60
private let earliestNormalOffset = 0xA0
private let earliestHighOffset = 0xB0
private let slotNormalOffset = 0xC0
private let startReturnOffset = 0xD0
private let lowReturnOffset = 0xD8

nonisolated(unsafe) private var syncBlock: UInt = 0 // 0 = not initialized

private var blockPointer: UnsafeMutableRawPointer { UnsafeMutableRawPointer(bitPattern: syncBlock)! }
private var state: FlashSyncState { FlashSyncState(unsafeAddress: syncBlock + UInt(stateOffset)) }

private func storeRequest(at offset: Int, type: UInt8, priority: UInt8, lengthOrDistance: UInt32, second: UInt32) {
    let p = blockPointer + offset
    // mpsl_timeslot_request_t: request_type @0, params @4; hfclk @4, priority @5,
    // earliest.length_us @8 / timeout_us @12, normal.distance_us @8 / length_us @12
    // (layout checked with arm-none-eabi-gcc offsetof against mpsl_timeslot.h).
    p.storeBytes(of: type, toByteOffset: 0, as: UInt8.self)
    p.storeBytes(of: hfclkNoGuarantee, toByteOffset: 4, as: UInt8.self)
    p.storeBytes(of: priority, toByteOffset: 5, as: UInt8.self)
    p.storeBytes(of: lengthOrDistance, toByteOffset: 8, as: UInt32.self)
    p.storeBytes(of: second, toByteOffset: 12, as: UInt32.self)
}

/// Called from mpsl_glue_init() right after mpsl_init(). If anything fails the
/// sync stays unavailable and flash ops fail rather than stalling the radio.
func smkFlashSyncInit() {
    let block = UnsafeMutableRawPointer.allocate(byteCount: blockBytes, alignment: 4)
    block.initializeMemory(as: UInt8.self, repeating: 0, count: blockBytes)
    guard mpsl_timeslot_session_count_set(block + ctxOffset, 1) == 0 else { return }
    syncBlock = UInt(bitPattern: block)
    // First request of an op: EARLIEST (type 0), NORMAL priority.
    storeRequest(at: earliestNormalOffset, type: 0, priority: priorityNormal,
                 lengthOrDistance: slotLengthUs, second: firstSlotTimeoutUs)
    // Re-request after a refused slot: EARLIEST at HIGH priority, longest timeout.
    storeRequest(at: earliestHighOffset, type: 0, priority: priorityHigh,
                 lengthOrDistance: slotLengthUs, second: timeoutMaxUs)
    // Continuation from inside a slot: NORMAL (type 1), distance from this slot's start.
    storeRequest(at: slotNormalOffset, type: 1, priority: priorityNormal,
                 lengthOrDistance: slotLengthUs, second: slotLengthUs)
    // The low-priority return struct stays all zero: ACTION_NONE, forever.
}

private func plan(_ s: FlashSyncState) -> NvmcWorkPlan {
    if s.kind.read().value == 0 {
        return .erase(firstOffset: Int(s.firstOffset.read().value), pageCount: Int(s.unitCount.read().value),
                      pageSize: Int(s.pageSize.read().value))
    }
    return .program(wordCount: Int(s.unitCount.read().value))
}

// The signal callback. START and the low-priority signals come from different
// contexts (RTC0 interrupt vs mpsl_low_priority_process); it only touches the
// shared block through volatile registers. See the interleaving notes above.
private func timeslotSignal(_ session: UInt8, _ signal: UInt32) -> UnsafeMutableRawPointer? {
    let s = state
    if signal == signalBlocked || signal == signalCancelled || signal == signalSessionIdle {
        // Low-priority context: flags only, and the never-written NONE struct.
        if signal == signalSessionIdle {
            s.idle.write { $0.value = 1 }
        } else {
            s.rerequest.write { $0.value = 1 }
        }
        return blockPointer + lowReturnOffset
    }
    let ret = blockPointer + startReturnOffset
    var action = actionEnd // anything unexpected inside a slot ends it
    if signal == signalStart {
        let word = s.phase.read().value
        if (word & 0xFF) == phaseRunning && s.planGen.read().value == (word >> 8) {
            atomicMemoryFence(ordering: .sequentiallyConsistent)
            if s.abort.read().value != 0 {
                s.phase.write { $0.value = phaseWord(word >> 8, phaseFailed) }
            } else {
                let p = plan(s)
                let i = Int(s.index.read().value)
                if let step = p.step(at: i) {
                    nvmcExecute(step, dst: Int(s.dst.read().value), src: Int(s.src.read().value))
                    s.index.write { $0.value = UInt32(i + 1) }
                }
                if i + 1 < p.stepCount {
                    action = actionRequest
                    ret.storeBytes(of: UInt32(UInt(bitPattern: blockPointer + slotNormalOffset)), toByteOffset: 4, as: UInt32.self)
                } else {
                    s.phase.write { $0.value = phaseWord(word >> 8, phaseDone) }
                }
            }
        }
        // else: stray slot of a finished or not yet published op: end, touch nothing.
    } else if signal == signalInvalidReturn {
        s.abort.write { $0.value = 1 }
    }
    ret.storeBytes(of: action, toByteOffset: 0, as: UInt8.self)
    return ret
}

/// true = accepted, or -EAGAIN (a request is already pending: as good as accepted).
private func requestEarliest(_ s: FlashSyncState, escalated: Bool) -> Bool {
    let request = blockPointer + (escalated ? earliestHighOffset : earliestNormalOffset)
    let rc = mpsl_timeslot_request(UInt8(truncatingIfNeeded: s.sessionId.read().value), UnsafeRawPointer(request))
    return rc == 0 || rc == eagain
}

/// Waits (in main context) until the op's session is idle again. MPSL's
/// BLOCKED, CANCELLED and IDLE signals only arrive through
/// mpsl_low_priority_process, so the loop must call it. Deliberately does not
/// run smk_platform_poll: the op may itself be inside BTstack's run loop or
/// the keymap upload service. Returns true when the op finished, false on
/// failure or the deadline. Own symbol for tools/build_all.sh --check-polls.
@c
@inline(never)
func smk_nrf_flash_sync_wait() -> Bool {
    let s = state
    let start = smk_now_ms()
    var doneSeenAt: UInt32? = nil
    while true {
        mpsl_low_priority_process()
        let word = s.phase.read().value
        let phase = word & 0xFF
        let idle = s.idle.read().value != 0
        // The flash work is complete at phaseDone; SESSION_IDLE only says MPSL
        // is ready for the next request. Do not fail a finished op if that
        // signal is late.
        if phase == phaseDone {
            if idle { return true }
            let now = smk_now_ms()
            if doneSeenAt == nil { doneSeenAt = now }
            if now &- doneSeenAt! >= 100 { return true }
        }
        if phase == phaseFailed { return false }
        // Session went idle (or a request was refused) before the op finished:
        // ask again, at HIGH priority. Clear first, re-read the phase right
        // before requesting; -EAGAIN (already pending) is not a failure and
        // does not ask for another request.
        if phase == phaseRunning && (idle || s.rerequest.read().value != 0) {
            s.idle.write { $0.value = 0 }
            s.rerequest.write { $0.value = 0 }
            if s.phase.read().value == word && !requestEarliest(s, escalated: true) { return false }
        }
        if smk_now_ms() &- start >= opDeadlineMs { return false }
    }
}

/// nil = MPSL is not running, use the direct path. true/false = the op's result.
func nrfFlashSyncRun(_ plan: NvmcWorkPlan, dst: Int, src: Int) -> Bool? {
    guard mpsl_is_initialized() else { return nil }
    guard syncBlock != 0 else { return false } // MPSL runs but timeslots are not set up: never stall the radio
    let s = state
    guard plan.stepCount > 0 else { return true }
    guard s.busy.read().value == 0 else { return false } // never nested: the op is not reentrant
    s.busy.write { $0.value = 1 }
    defer { s.busy.write { $0.value = 0 } }

    if s.sessionOpen.read().value == 0 {
        var id: UInt8 = 0
        guard mpsl_timeslot_session_open(timeslotSignal, &id) == 0 else { return false }
        s.sessionId.write { $0.value = UInt32(id) }
        s.sessionOpen.write { $0.value = 1 }
    }
    // Publish the op: not-running first, so a stray START ends without NVMC
    // work while the plan is half written; running last.
    let gen = (s.phase.read().value >> 8) &+ 1
    s.phase.write { $0.value = phaseWord(gen, phaseIdle) }
    atomicMemoryFence(ordering: .sequentiallyConsistent)
    s.abort.write { $0.value = 0 }
    s.rerequest.write { $0.value = 0 }
    s.idle.write { $0.value = 0 }
    s.kind.write { $0.value = plan.kind == .erase ? 0 : 1 }
    s.firstOffset.write { $0.value = UInt32(truncatingIfNeeded: plan.firstOffset) }
    s.pageSize.write { $0.value = UInt32(truncatingIfNeeded: plan.pageSize) }
    s.unitCount.write { $0.value = UInt32(truncatingIfNeeded: plan.unitCount) }
    s.dst.write { $0.value = UInt32(truncatingIfNeeded: dst) }
    s.src.write { $0.value = UInt32(truncatingIfNeeded: src) }
    s.index.write { $0.value = 0 }
    s.planGen.write { $0.value = gen }
    atomicMemoryFence(ordering: .sequentiallyConsistent)
    s.phase.write { $0.value = phaseWord(gen, phaseRunning) }
    atomicMemoryFence(ordering: .sequentiallyConsistent)

    var ok = requestEarliest(s, escalated: false) && smk_nrf_flash_sync_wait()
    if !ok {
        // Stop any further slot from touching flash (phase is no longer
        // running), then drop the session (a slot in progress finishes first;
        // a scheduled one is cancelled).
        s.phase.write { $0.value = phaseWord(gen, phaseFailed) }
        atomicMemoryFence(ordering: .sequentiallyConsistent)
        s.abort.write { $0.value = 1 }
        _ = mpsl_timeslot_session_close(UInt8(truncatingIfNeeded: s.sessionId.read().value))
        s.sessionOpen.write { $0.value = 0 }
        ok = false
    }
    return ok
}
