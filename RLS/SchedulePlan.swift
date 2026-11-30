import Foundation

/// Pure scheduling logic (no HomeKit), so it can be tested in isolation.
enum PowerAction: String, CaseIterable, Sendable {
    case on = "On"
    case off = "Off"
}

struct PlannedFire: Hashable, Sendable {
    let action: PowerAction
    /// Weekday the base time belongs to (Calendar convention: 1 = Sunday … 7 = Saturday).
    let baseWeekday: Int
    /// Weekday the trigger actually fires on (differs from baseWeekday if jitter crosses midnight).
    let weekday: Int
    let hour: Int
    let minute: Int

    var minuteOfWeek: Int { (weekday - 1) * 1440 + hour * 60 + minute }
}

struct ScheduleSettings: Sendable {
    var onMinute: Int          // minutes after midnight
    var offMinute: Int
    var windowMinutes: Int     // total width of the random window
    var minutesBefore: Int     // how far the window starts before the base time

    /// Allowed offsets in whole minutes, e.g. window 20, before 5 -> -5...15.
    var offsetRange: ClosedRange<Int> {
        let before = min(max(minutesBefore, 0), windowMinutes)
        return -before...(windowMinutes - before)
    }
}

enum SchedulePlanner {
    /// One on- and one off-fire per weekday, each at base time + a random whole-minute offset.
    static func plan<R: RandomNumberGenerator>(_ s: ScheduleSettings, using rng: inout R) -> [PlannedFire] {
        var result: [PlannedFire] = []
        for baseWeekday in 1...7 {
            for action in PowerAction.allCases {
                let base = action == .on ? s.onMinute : s.offMinute
                let offset = Int.random(in: s.offsetRange, using: &rng)
                result.append(fire(action: action, baseWeekday: baseWeekday, minuteOfDay: base + offset))
            }
        }
        return result.sorted { $0.minuteOfWeek < $1.minuteOfWeek }
    }

    static func plan(_ s: ScheduleSettings) -> [PlannedFire] {
        var rng = SystemRandomNumberGenerator()
        return plan(s, using: &rng)
    }

    /// Normalises a possibly out-of-range minute-of-day (negative or >= 1440) onto the right weekday.
    static func fire(action: PowerAction, baseWeekday: Int, minuteOfDay: Int) -> PlannedFire {
        let dayShift = Int((Double(minuteOfDay) / 1440).rounded(.down))
        let m = minuteOfDay - dayShift * 1440
        let weekday = ((baseWeekday - 1 + dayShift) % 7 + 7) % 7 + 1
        return PlannedFire(action: action, baseWeekday: baseWeekday, weekday: weekday, hour: m / 60, minute: m % 60)
    }

    static let weekdaySymbols = Calendar(identifier: .gregorian).shortWeekdaySymbols  // index 0 = Sunday
}
