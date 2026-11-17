// Active/idle mode tracking for the ESP32-C6 idle scan
// (docs/superpowers/specs/2026-11-16-smk-kbd-battery-design.md, 4.1-4.2).
//
// Pure: the caller supplies the FreeRTOS tick count, so the thresholds are
// whole ticks and wrapping UInt32 subtraction keeps it correct across a tick
// counter wrap. ESP32-C6 only: this file is referenced from
// `#if SMK_TARGET_ESP32C6` code, so only main/CMakeLists.txt lists it (the
// six-lists rule is for files every target compiles). Package.swift globs the
// directory, so host tests see it.

struct IdlePolicy {
    enum Transition: Equatable {
        case none
        case enteredIdle
        case leftIdle
    }

    private(set) var isIdle = false
    private var lastActivityTick: UInt32
    /// 0 disables idling entirely.
    let idleAfterTicks: UInt32

    init(nowTick: UInt32, idleAfterTicks: UInt32) {
        self.lastActivityTick = nowTick
        self.idleAfterTicks = idleAfterTicks
    }

    /// Call once per loop iteration, active or idle. While idle the caller
    /// passes the probe result as `activity`.
    mutating func update(activity: Bool, nowTick: UInt32) -> Transition {
        if activity {
            lastActivityTick = nowTick
            if isIdle {
                isIdle = false
                return .leftIdle
            }
            return .none
        }
        if !isIdle && idleAfterTicks != 0 && nowTick &- lastActivityTick >= idleAfterTicks {
            isIdle = true
            return .enteredIdle
        }
        return .none
    }
}

/// Wrap-safe "has `deadline` been reached at `now`" for a free-running UInt32
/// tick counter: true when `now` is at or past `deadline` by less than half
/// the counter range.
func idleTickReached(now: UInt32, deadline: UInt32) -> Bool {
    now &- deadline < 0x8000_0000
}

/// Ticks from `now` until `deadline`; 0 when already reached.
func idleTicksUntil(now: UInt32, deadline: UInt32) -> UInt32 {
    idleTickReached(now: now, deadline: deadline) ? 0 : deadline &- now
}
