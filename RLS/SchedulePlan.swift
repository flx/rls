import Foundation

/// Pure scheduling logic (no HomeKit), so it can be tested in isolation.
enum PowerAction: String, CaseIterable, Codable, Sendable {
    case on = "On"
    case off = "Off"
}

/// One on/off pair. If `offMinute <= onMinute` the slot runs past midnight (off fires the next day).
struct TimeSlot: Identifiable, Hashable, Codable, Sendable {
    static let allWeekdays: Set<Int> = Set(1...7)

    var id = UUID()
    var onMinute: Int      // minutes after midnight
    var offMinute: Int
    /// Days the slot switches on (Calendar convention: 1 = Sunday … 7 = Saturday).
    /// For an overnight slot the off fires the following morning.
    var weekdays: Set<Int> = TimeSlot.allWeekdays
    /// Total width of the random window, in minutes.
    var windowMinutes: Int = TimeSlot.defaultWindow
    /// How far the window opens before the set time, in minutes.
    var minutesBefore: Int = TimeSlot.defaultBefore

    static let defaultWindow = 20
    static let defaultBefore = 5

    init(id: UUID = UUID(), onMinute: Int, offMinute: Int, weekdays: Set<Int> = TimeSlot.allWeekdays,
         windowMinutes: Int = TimeSlot.defaultWindow, minutesBefore: Int = TimeSlot.defaultBefore) {
        self.id = id
        self.onMinute = onMinute
        self.offMinute = offMinute
        self.weekdays = weekdays
        self.windowMinutes = windowMinutes
        self.minutesBefore = minutesBefore
    }

    /// Fallback window values for slots saved before they were per slot:
    /// the old app-wide setting if one was stored, otherwise the defaults.
    nonisolated(unsafe) static var legacyWindow: () -> (window: Int, before: Int) = {
        let d = UserDefaults.standard
        return ((d.object(forKey: "windowMinutes") as? Int) ?? defaultWindow,
                (d.object(forKey: "minutesBefore") as? Int) ?? defaultBefore)
    }

    // Older saved slots may lack weekdays (-> every day) and window fields (-> legacy setting).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        onMinute = try c.decode(Int.self, forKey: .onMinute)
        offMinute = try c.decode(Int.self, forKey: .offMinute)
        weekdays = try c.decodeIfPresent(Set<Int>.self, forKey: .weekdays) ?? TimeSlot.allWeekdays
        let legacy = TimeSlot.legacyWindow()
        windowMinutes = try c.decodeIfPresent(Int.self, forKey: .windowMinutes) ?? legacy.window
        minutesBefore = try c.decodeIfPresent(Int.self, forKey: .minutesBefore) ?? legacy.before
    }

    /// Allowed offsets in whole minutes, e.g. window 20, before 5 -> -5...15.
    var offsetRange: ClosedRange<Int> {
        let window = max(windowMinutes, 0)
        let before = min(max(minutesBefore, 0), window)
        return -before...(window - before)
    }

    var isOvernight: Bool { offMinute <= onMinute }
    /// Off time measured from the start of the on-day (may exceed 1440).
    var offMinuteFromOnDay: Int { isOvernight ? offMinute + 1440 : offMinute }
}

struct PlannedFire: Hashable, Sendable {
    let action: PowerAction
    let slot: Int            // index into the slot list
    /// Weekday the slot starts on (Calendar convention: 1 = Sunday … 7 = Saturday).
    let baseWeekday: Int
    /// Weekday the trigger actually fires on (differs if the slot or jitter crosses midnight).
    let weekday: Int
    let hour: Int
    let minute: Int

    var minuteOfWeek: Int { (weekday - 1) * 1440 + hour * 60 + minute }
}

struct ScheduleSettings: Sendable {
    var slots: [TimeSlot]
}

enum SchedulePlanner {
    /// For every slot and weekday: one on- and one off-fire at base time + random whole-minute offset.
    static func plan<R: RandomNumberGenerator>(_ s: ScheduleSettings, using rng: inout R) -> [PlannedFire] {
        var result: [PlannedFire] = []
        for (index, slot) in s.slots.enumerated() {
            for baseWeekday in slot.weekdays.sorted() {
                for action in PowerAction.allCases {
                    let base = action == .on ? slot.onMinute : slot.offMinuteFromOnDay
                    let offset = Int.random(in: slot.offsetRange, using: &rng)
                    result.append(fire(action: action, slot: index, baseWeekday: baseWeekday, minuteOfDay: base + offset))
                }
            }
        }
        return result.sorted { ($0.minuteOfWeek, $0.action == .on ? 0 : 1) < ($1.minuteOfWeek, $1.action == .on ? 0 : 1) }
    }

    static func plan(_ s: ScheduleSettings) -> [PlannedFire] {
        var rng = SystemRandomNumberGenerator()
        return plan(s, using: &rng)
    }

    /// Normalises a possibly out-of-range minute-of-day (negative or >= 1440) onto the right weekday.
    static func fire(action: PowerAction, slot: Int = 0, baseWeekday: Int, minuteOfDay: Int) -> PlannedFire {
        let dayShift = Int((Double(minuteOfDay) / 1440).rounded(.down))
        let m = minuteOfDay - dayShift * 1440
        let weekday = ((baseWeekday - 1 + dayShift) % 7 + 7) % 7 + 1
        return PlannedFire(action: action, slot: slot, baseWeekday: baseWeekday, weekday: weekday, hour: m / 60, minute: m % 60)
    }

    /// Human-readable problems: a slot whose off can come before its on, or slots whose windows interleave.
    static func problems(_ s: ScheduleSettings) -> [String] {
        var out: [String] = []
        // Interval each slot can occupy, measured from the on-day's midnight.
        let spans = s.slots.enumerated().map { i, slot in
            let r = slot.offsetRange
            return (i: i, start: slot.onMinute + r.lowerBound, latestOn: slot.onMinute + r.upperBound,
             earliestOff: slot.offMinuteFromOnDay + r.lowerBound, end: slot.offMinuteFromOnDay + r.upperBound)
        }
        for (i, slot) in s.slots.enumerated() where slot.weekdays.isEmpty {
            out.append("Slot \(i + 1) has no days ticked, so it creates nothing.")
        }
        for sp in spans where sp.earliestOff <= sp.latestOn {
            out.append("Slot \(sp.i + 1): on and off are closer than the window, so off may fire before on.")
        }
        // Pairwise overlap: b shifted by `day` days overlaps a in time, on a day both actually run.
        for a in spans {
            for b in spans where b.i > a.i {
                let daysA = s.slots[a.i].weekdays, daysB = s.slots[b.i].weekdays
                let overlaps = (-1...1).contains { day in
                    let bs = b.start + day * 1440, be = b.end + day * 1440
                    guard a.start <= be && bs <= a.end else { return false }
                    // b on weekday w+day lines up with a on weekday w.
                    return daysA.contains { w in daysB.contains(((w - 1 + day) % 7 + 7) % 7 + 1) }
                }
                if overlaps { out.append("Slots \(a.i + 1) and \(b.i + 1) overlap.") }
            }
        }
        return out
    }

    static let weekdaySymbols = Calendar(identifier: .gregorian).shortWeekdaySymbols  // index 0 = Sunday
}

// MARK: - Grouping into automations

/// Identifies one automation independent of its (random) times: on or off, and the weekday it
/// fires on. Each automation holds one time per slot that fires that day, so an outlet needs at
/// most 14 automations however many slots it has (HomeKit caps automations per home).
/// Encoded in the trigger name so a re-roll can find and move it.
struct TriggerKey: Hashable, Sendable, Comparable {
    let action: PowerAction
    let weekday: Int         // 1 = Sunday

    init(action: PowerAction, weekday: Int) {
        self.action = action
        self.weekday = weekday
    }

    init(_ fire: PlannedFire) {
        self.init(action: fire.action, weekday: fire.weekday)
    }

    /// Fixed English day names so the key doesn't change with the Mac's language.
    static let dayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    /// e.g. "On Mon"
    var suffix: String { "\(action.rawValue) \(Self.dayNames[weekday - 1])" }

    /// Parses the part after the last " · " of a trigger name; nil for older per-slot names
    /// ("S1 On Mon", "S1 On Mon 20:57"), which a re-roll replaces.
    init?(triggerName: String) {
        guard let range = triggerName.range(of: " · ", options: .backwards) else { return nil }
        let parts = triggerName[range.upperBound...].split(separator: " ")
        guard parts.count == 2,
              let action = PowerAction(rawValue: String(parts[0])),
              let day = Self.dayNames.firstIndex(of: String(parts[1])) else { return nil }
        self.init(action: action, weekday: day + 1)
    }

    static func < (a: TriggerKey, b: TriggerKey) -> Bool {
        (a.weekday, a.action == .on ? 0 : 1) < (b.weekday, b.action == .on ? 0 : 1)
    }
}

/// One automation to write: all fire times (minutes after midnight, sorted, distinct) of one
/// action on one weekday.
struct TriggerPlan: Hashable, Sendable {
    let key: TriggerKey
    let minutes: [Int]
}

extension SchedulePlanner {
    /// Groups a plan's fires into one automation per action and weekday.
    static func group(_ plan: [PlannedFire]) -> [TriggerPlan] {
        Dictionary(grouping: plan, by: TriggerKey.init)
            .map { key, fires in TriggerPlan(key: key, minutes: Set(fires.map { $0.hour * 60 + $0.minute }).sorted()) }
            .sorted { $0.key < $1.key }
    }
}

extension ScheduleSettings {
    /// Automations a schedule needs, counted at the slots' set times (a window that crosses
    /// midnight can move a fire to the neighbouring day, so a roll may differ by one or two).
    var automationCount: Int {
        var keys: Set<TriggerKey> = []
        for slot in slots {
            for day in slot.weekdays {
                keys.insert(TriggerKey(SchedulePlanner.fire(action: .on, baseWeekday: day, minuteOfDay: slot.onMinute)))
                keys.insert(TriggerKey(SchedulePlanner.fire(action: .off, baseWeekday: day, minuteOfDay: slot.offMinuteFromOnDay)))
            }
        }
        return keys.count
    }
}

/// What a re-roll has to do, given the automations that already exist.
struct Reconciliation: Sendable {
    struct Update: Sendable {
        let key: TriggerKey
        let minutes: [Int]
        let timesChanged: Bool
    }

    var updates: [Update] = []
    var creates: [TriggerPlan] = []
    var removes: [TriggerKey] = []

    /// HomeKit calls needed for automations: move times (1), create (3), remove (1).
    var callCount: Int {
        updates.filter(\.timesChanged).count + creates.count * 3 + removes.count
    }

    /// `existing`: the fire times (minutes after midnight) each existing automation holds.
    static func make(plan: [TriggerPlan], existing: [TriggerKey: [Int]]) -> Reconciliation {
        var r = Reconciliation()
        var unused = existing
        for item in plan {
            if let current = unused.removeValue(forKey: item.key) {
                r.updates.append(Update(key: item.key, minutes: item.minutes,
                                        timesChanged: Set(current) != Set(item.minutes)))
            } else {
                r.creates.append(item)
            }
        }
        r.removes = unused.keys.sorted()
        return r
    }
}

// MARK: - Day view

/// One switch event of an outlet in the weekly cycle.
struct SwitchEvent: Hashable, Sendable {
    let weekday: Int         // 1 = Sunday
    let minuteOfDay: Int
    let action: PowerAction

    var minuteOfWeek: Int { (weekday - 1) * 1440 + minuteOfDay }
}

/// A stretch of one day during which the outlet is on: [start, end) in minutes after midnight.
struct OnSegment: Hashable, Sendable {
    let weekday: Int
    let start: Int
    let end: Int
}

enum DaySchedule {
    static let minutesPerWeek = 7 * 1440

    /// Replays the week's on/off events (which repeat every week) and returns the on-stretches,
    /// split at midnight. The state at the start of the week is the state after the week's last event.
    static func onSegments(_ events: [SwitchEvent]) -> [OnSegment] {
        let sorted = events.sorted { ($0.minuteOfWeek, $0.action == .off ? 0 : 1) < ($1.minuteOfWeek, $1.action == .off ? 0 : 1) }
        guard let last = sorted.last else { return [] }
        guard sorted.contains(where: { $0.action == .off }) else {
            return (1...7).map { OnSegment(weekday: $0, start: 0, end: 1440) }   // only "on": always on
        }
        guard sorted.contains(where: { $0.action == .on }) else { return [] }

        var spans: [(Int, Int)] = []          // minute-of-week ranges
        var onSince: Int? = last.action == .on ? 0 : nil
        for e in sorted {
            switch e.action {
            case .on where onSince == nil: onSince = e.minuteOfWeek
            case .off: if let start = onSince { spans.append((start, e.minuteOfWeek)); onSince = nil }
            default: break
            }
        }
        if let start = onSince { spans.append((start, minutesPerWeek)) }

        var out: [OnSegment] = []
        for (start, end) in spans where end > start {
            var t = start
            while t < end {
                let day = t / 1440
                let dayEnd = min(end, (day + 1) * 1440)
                out.append(OnSegment(weekday: day + 1, start: t - day * 1440, end: dayEnd - day * 1440))
                t = dayEnd
            }
        }
        return out
    }
}
