import XCTest

final class SchedulePlannerTests: XCTestCase {
    /// Deterministic generator for tests that check exact days (SplitMix64).
    private struct FixedRNG: RandomNumberGenerator {
        var state: UInt64 = 42
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
    private var fixedRNG = FixedRNG()

    private let evening = TimeSlot(onMinute: 18 * 60, offMinute: 21 * 60)
    private let morning = TimeSlot(onMinute: 6 * 60 + 30, offMinute: 7 * 60 + 30)

    /// Applies the same window to every slot (per-slot windows are tested separately).
    private func settings(_ slots: [TimeSlot], window: Int = 20, before: Int = 5) -> ScheduleSettings {
        ScheduleSettings(slots: slots.map { var s = $0; s.windowMinutes = window; s.minutesBefore = before; return s })
    }

    func testOffsetRangeMatchesSpecExample() {
        // "off at 9pm" -> between 8:55 and 9:15
        XCTAssertEqual(evening.offsetRange, -5...15)
    }

    func testEachSlotUsesItsOwnWindow() {
        let tight = TimeSlot(onMinute: 7 * 60, offMinute: 8 * 60, windowMinutes: 0, minutesBefore: 0)
        let loose = TimeSlot(onMinute: 18 * 60, offMinute: 21 * 60, windowMinutes: 60, minutesBefore: 30)
        let s = ScheduleSettings(slots: [tight, loose])
        for _ in 0..<300 {
            for f in SchedulePlanner.plan(s) {
                let slot = s.slots[f.slot]
                let base = f.action == .on ? slot.onMinute : slot.offMinute
                let delta = f.hour * 60 + f.minute - base
                if f.slot == 0 { XCTAssertEqual(delta, 0) } else { XCTAssertTrue((-30...30).contains(delta), "\(f)") }
            }
        }
        XCTAssertEqual(s.automationCount, 14)   // one on and one off per day, both slots share them
    }

    func testOldSavedSlotsUseLegacyWindowSetting() throws {
        let saved = TimeSlot.legacyWindow
        defer { TimeSlot.legacyWindow = saved }
        TimeSlot.legacyWindow = { (window: 10, before: 2) }
        let json = #"[{"id":"\#(UUID().uuidString)","onMinute":60,"offMinute":120,"weekdays":[2]}]"#
        let slot = try XCTUnwrap(try JSONDecoder().decode([TimeSlot].self, from: Data(json.utf8)).first)
        XCTAssertEqual([slot.windowMinutes, slot.minutesBefore], [10, 2])
        XCTAssertEqual(slot.offsetRange, -2...8)
    }

    func testWindowRoundTripsThroughJSON() throws {
        let slot = TimeSlot(onMinute: 60, offMinute: 120, weekdays: [3], windowMinutes: 45, minutesBefore: 15)
        let back = try JSONDecoder().decode(TimeSlot.self, from: JSONEncoder().encode(slot))
        XCTAssertEqual(back, slot)
    }

    func testOnePerActionPerSlotPerDayWithinWindow() {
        let s = settings([morning, evening])
        for _ in 0..<500 {
            let plan = SchedulePlanner.plan(s)
            XCTAssertEqual(plan.count, 28)
            for slot in 0..<2 {
                for action in PowerAction.allCases {
                    let days = plan.filter { $0.slot == slot && $0.action == action }.map(\.baseWeekday)
                    XCTAssertEqual(days.sorted(), Array(1...7))
                }
            }
            for f in plan {
                let slot = s.slots[f.slot]
                let base = f.action == .on ? slot.onMinute : slot.offMinute
                XCTAssertTrue(slot.offsetRange.contains(f.hour * 60 + f.minute - base), "\(f)")
                XCTAssertEqual(f.weekday, f.baseWeekday)
            }
        }
    }

    func testOvernightSlotFiresOffNextDay() {
        let s = settings([TimeSlot(onMinute: 22 * 60, offMinute: 60)], window: 0, before: 0)
        let plan = SchedulePlanner.plan(s)
        let satOff = plan.first { $0.action == .off && $0.baseWeekday == 7 }!
        XCTAssertEqual([satOff.weekday, satOff.hour, satOff.minute], [1, 1, 0])  // Sat night -> Sun 01:00
        XCTAssertTrue(SchedulePlanner.problems(s).isEmpty)
    }

    func testCrossesMidnightForward() {
        let f = SchedulePlanner.fire(action: .off, baseWeekday: 7, minuteOfDay: 23 * 60 + 55 + 10)
        XCTAssertEqual([f.weekday, f.hour, f.minute], [1, 0, 5])   // Sat 24:05 -> Sun 00:05
    }

    func testCrossesMidnightBackward() {
        let f = SchedulePlanner.fire(action: .on, baseWeekday: 1, minuteOfDay: -3)
        XCTAssertEqual([f.weekday, f.hour, f.minute], [7, 23, 57]) // Sun -00:03 -> Sat 23:57
    }

    func testZeroWindowIsExact() {
        let s = settings([TimeSlot(onMinute: 7 * 60, offMinute: 8 * 60)], window: 0, before: 0)
        XCTAssertTrue(SchedulePlanner.plan(s).allSatisfy { $0.minute == 0 })
    }

    func testNoProblemsForSeparateSlots() {
        XCTAssertTrue(SchedulePlanner.problems(settings([morning, evening])).isEmpty)
    }

    func testDetectsOverlappingSlots() {
        let s = settings([evening, TimeSlot(onMinute: 20 * 60, offMinute: 22 * 60)])
        XCTAssertEqual(SchedulePlanner.problems(s), ["Slots 1 and 2 overlap."])
    }

    func testDetectsOverlapAcrossMidnight() {
        let s = settings([TimeSlot(onMinute: 23 * 60, offMinute: 60), TimeSlot(onMinute: 50, offMinute: 3 * 60)])
        XCTAssertEqual(SchedulePlanner.problems(s), ["Slots 1 and 2 overlap."])
    }

    // MARK: Weekday selection

    func testOnlyTickedWeekdays() {
        let weekdays: Set<Int> = [2, 3, 4, 5, 6]   // Mon–Fri
        let s = settings([TimeSlot(onMinute: 7 * 60, offMinute: 8 * 60, weekdays: weekdays)])
        let plan = SchedulePlanner.plan(s)
        XCTAssertEqual(plan.count, 10)
        XCTAssertEqual(Set(plan.map(\.weekday)), weekdays)
    }

    func testOvernightSingleDayFiresOffNextMorning() {
        let s = settings([TimeSlot(onMinute: 22 * 60, offMinute: 60, weekdays: [6])], window: 0, before: 0)  // Fri night
        let plan = SchedulePlanner.plan(s)
        XCTAssertEqual(plan.map { [$0.weekday, $0.hour] }, [[6, 22], [7, 1]])  // Fri 22:00 on, Sat 01:00 off
    }

    func testNoDaysCreatesNothingAndWarns() {
        let s = settings([TimeSlot(onMinute: 7 * 60, offMinute: 8 * 60, weekdays: [])])
        XCTAssertTrue(SchedulePlanner.plan(s).isEmpty)
        XCTAssertEqual(SchedulePlanner.problems(s), ["Slot 1 has no days ticked, so it creates nothing."])
    }

    func testSameTimesOnDisjointDaysDoNotOverlap() {
        let s = settings([TimeSlot(onMinute: 18 * 60, offMinute: 21 * 60, weekdays: [2, 3, 4, 5, 6]),
                          TimeSlot(onMinute: 19 * 60, offMinute: 23 * 60, weekdays: [1, 7])])
        XCTAssertTrue(SchedulePlanner.problems(s).isEmpty)
    }

    func testOvernightOverlapsNextDaysEarlySlot() {
        // Fri 23:00 → Sat 01:00 overlaps a Saturday 00:30 slot, but not a Sunday one.
        let fri = TimeSlot(onMinute: 23 * 60, offMinute: 60, weekdays: [6])
        XCTAssertEqual(SchedulePlanner.problems(settings([fri, TimeSlot(onMinute: 30, offMinute: 3 * 60, weekdays: [7])])),
                       ["Slots 1 and 2 overlap."])
        XCTAssertTrue(SchedulePlanner.problems(settings([fri, TimeSlot(onMinute: 30, offMinute: 3 * 60, weekdays: [1])])).isEmpty)
    }

    func testOldSavedSlotsDecodeAsEveryDay() throws {
        let json = #"[{"id":"\#(UUID().uuidString)","onMinute":60,"offMinute":120}]"#
        let slots = try JSONDecoder().decode([TimeSlot].self, from: Data(json.utf8))
        XCTAssertEqual(slots.first?.weekdays, Set(1...7))
    }

    // MARK: Grouping and in-place re-roll

    func testTriggerKeyRoundTripsThroughName() {
        let key = TriggerKey(action: .off, weekday: 6)
        XCTAssertEqual(key.suffix, "Off Fri")
        XCTAssertEqual(TriggerKey(triggerName: "RLS Tapo Mini Plug 1 · \(key.suffix)"), key)
        // Service names may themselves contain " · "; only the last part counts.
        XCTAssertEqual(TriggerKey(triggerName: "RLS Plug · Desk · Off Fri"), key)
    }

    func testOlderPerSlotNamesAreNotReused() {
        XCTAssertNil(TriggerKey(triggerName: "RLS Outlet 1 · S1 On Mon"))
        XCTAssertNil(TriggerKey(triggerName: "RLS Outlet 1 · S1 On Mon 20:57"))
        XCTAssertNil(TriggerKey(triggerName: "RLS Outlet 1 On Mon 20:57"))
        XCTAssertNil(TriggerKey(triggerName: "RLS Outlet 1 · Up Mon"))
    }

    func testFourSlotsStillNeedOnly14Automations() {
        let slots = [(6, 7), (10, 11), (14, 15), (18, 21)].map { TimeSlot(onMinute: $0.0 * 60, offMinute: $0.1 * 60) }
        let s = settings(slots)
        XCTAssertEqual(s.automationCount, 14)
        for _ in 0..<200 {
            let groups = SchedulePlanner.group(SchedulePlanner.plan(s))
            XCTAssertEqual(groups.count, 14)
            XCTAssertTrue(groups.allSatisfy { $0.minutes.count == 4 && $0.minutes == $0.minutes.sorted() })
        }
    }

    func testGroupKeepsEveryFireAndUsesFireWeekday() {
        let overnight = TimeSlot(onMinute: 22 * 60, offMinute: 60, weekdays: [6])   // Fri 22:00 → Sat 01:00
        let groups = SchedulePlanner.group(SchedulePlanner.plan(settings([overnight, evening]), using: &fixedRNG))
        XCTAssertEqual(groups.map(\.minutes.count).reduce(0, +), 16)
        XCTAssertTrue(groups.contains { $0.key == TriggerKey(action: .off, weekday: 7) && $0.minutes.contains { (55...75).contains($0) } })
        XCTAssertEqual(settings([overnight]).automationCount, 2)
    }

    func testSameMinuteFromTwoSlotsIsOneEvent() {
        let a = SchedulePlanner.fire(action: .on, slot: 0, baseWeekday: 2, minuteOfDay: 600)
        let b = SchedulePlanner.fire(action: .on, slot: 1, baseWeekday: 2, minuteOfDay: 600)
        XCTAssertEqual(SchedulePlanner.group([a, b]), [TriggerPlan(key: TriggerKey(action: .on, weekday: 2), minutes: [600])])
    }

    private func existing(for groups: [TriggerPlan]) -> [TriggerKey: [Int]] {
        Dictionary(uniqueKeysWithValues: groups.map { ($0.key, $0.minutes) })
    }

    private func groups(_ s: ScheduleSettings) -> [TriggerPlan] { SchedulePlanner.group(SchedulePlanner.plan(s)) }

    func testRerollWithSameSlotsOnlyMoves() {
        let s = settings([morning, evening], window: 60, before: 30)
        let r = Reconciliation.make(plan: groups(s), existing: existing(for: groups(s)))
        XCTAssertEqual(r.updates.count, 14)
        XCTAssertTrue(r.creates.isEmpty)
        XCTAssertTrue(r.removes.isEmpty)
        XCTAssertLessThanOrEqual(r.callCount, 14)
    }

    func testUnchangedTimesNeedNoCalls() {
        let g = groups(settings([evening], window: 0, before: 0))
        XCTAssertEqual(Reconciliation.make(plan: g, existing: existing(for: g)).callCount, 0)
    }

    func testTimeOrderDoesNotCountAsChange() {
        let plan = [TriggerPlan(key: TriggerKey(action: .on, weekday: 2), minutes: [60, 600])]
        let r = Reconciliation.make(plan: plan, existing: [TriggerKey(action: .on, weekday: 2): [600, 60]])
        XCTAssertEqual(r.updates.first?.timesChanged, false)
    }

    func testAddingADayCreatesOnlyThatDay() {
        let weekdaysOnly = TimeSlot(onMinute: 18 * 60, offMinute: 21 * 60, weekdays: [2, 3, 4, 5, 6])
        var withSat = weekdaysOnly; withSat.weekdays.insert(7)
        let r = Reconciliation.make(plan: groups(settings([withSat])), existing: existing(for: groups(settings([weekdaysOnly]))))
        XCTAssertEqual(r.updates.count, 10)
        XCTAssertEqual(Set(r.creates.map(\.key)), [TriggerKey(action: .on, weekday: 7), TriggerKey(action: .off, weekday: 7)])
        XCTAssertTrue(r.removes.isEmpty)
        XCTAssertEqual(r.callCount, r.updates.filter(\.timesChanged).count + 6)
    }

    func testRemovingASlotMovesTheSharedAutomations() {
        let r = Reconciliation.make(plan: groups(settings([morning])), existing: existing(for: groups(settings([morning, evening]))))
        XCTAssertEqual(r.updates.count, 14)
        XCTAssertTrue(r.updates.allSatisfy { $0.timesChanged && $0.minutes.count == 1 })
        XCTAssertTrue(r.removes.isEmpty)
    }

    func testRemovingAllDaysButOneRemovesTheRest() {
        var monOnly = evening; monOnly.weekdays = [2]
        let r = Reconciliation.make(plan: groups(settings([monOnly])), existing: existing(for: groups(settings([evening]))))
        XCTAssertEqual(r.updates.count, 2)
        XCTAssertEqual(r.removes.count, 12)
        XCTAssertFalse(r.removes.contains { $0.weekday == 2 })
    }

    // MARK: Day view

    private func ev(_ day: Int, _ h: Int, _ m: Int, _ a: PowerAction) -> SwitchEvent {
        SwitchEvent(weekday: day, minuteOfDay: h * 60 + m, action: a)
    }

    func testSimpleEveningSegment() {
        let segs = DaySchedule.onSegments([ev(2, 18, 2, .on), ev(2, 21, 7, .off)])
        XCTAssertEqual(segs, [OnSegment(weekday: 2, start: 18 * 60 + 2, end: 21 * 60 + 7)])
    }

    func testOvernightSplitsAtMidnight() {
        let segs = DaySchedule.onSegments([ev(6, 22, 0, .on), ev(7, 1, 0, .off)])  // Fri 22:00 → Sat 01:00
        XCTAssertEqual(segs, [OnSegment(weekday: 6, start: 1320, end: 1440), OnSegment(weekday: 7, start: 0, end: 60)])
    }

    func testWrapsAroundTheWeek() {
        let segs = DaySchedule.onSegments([ev(7, 23, 0, .on), ev(1, 0, 30, .off)])  // Sat 23:00 → Sun 00:30
        XCTAssertEqual(Set(segs), [OnSegment(weekday: 1, start: 0, end: 30), OnSegment(weekday: 7, start: 1380, end: 1440)])
    }

    func testOnlyOnMeansAlwaysOnAndOnlyOffMeansNever() {
        XCTAssertEqual(DaySchedule.onSegments([ev(3, 8, 0, .on)]).count, 7)
        XCTAssertTrue(DaySchedule.onSegments([ev(3, 8, 0, .off)]).isEmpty)
        XCTAssertTrue(DaySchedule.onSegments([]).isEmpty)
    }

    func testPlannedWeekRoundTripsToSegments() {
        let s = settings([morning, evening], window: 0, before: 0)
        let events = SchedulePlanner.plan(s).map { SwitchEvent(weekday: $0.weekday, minuteOfDay: $0.hour * 60 + $0.minute, action: $0.action) }
        let segs = DaySchedule.onSegments(events)
        XCTAssertEqual(segs.count, 14)
        XCTAssertTrue(segs.contains(OnSegment(weekday: 4, start: 6 * 60 + 30, end: 7 * 60 + 30)))
        XCTAssertTrue(segs.contains(OnSegment(weekday: 4, start: 18 * 60, end: 21 * 60)))
    }

    func testDetectsSlotShorterThanWindow() {
        let s = settings([TimeSlot(onMinute: 18 * 60, offMinute: 18 * 60 + 15)])
        XCTAssertEqual(SchedulePlanner.problems(s).count, 1)
    }
}
