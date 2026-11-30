import XCTest

final class SchedulePlannerTests: XCTestCase {
    private let evening = TimeSlot(onMinute: 18 * 60, offMinute: 21 * 60)
    private let morning = TimeSlot(onMinute: 6 * 60 + 30, offMinute: 7 * 60 + 30)

    private func settings(_ slots: [TimeSlot], window: Int = 20, before: Int = 5) -> ScheduleSettings {
        ScheduleSettings(slots: slots, windowMinutes: window, minutesBefore: before)
    }

    func testOffsetRangeMatchesSpecExample() {
        // "off at 9pm" -> between 8:55 and 9:15
        XCTAssertEqual(settings([evening]).offsetRange, -5...15)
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
                XCTAssertTrue(s.offsetRange.contains(f.hour * 60 + f.minute - base), "\(f)")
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

    func testDetectsSlotShorterThanWindow() {
        let s = settings([TimeSlot(onMinute: 18 * 60, offMinute: 18 * 60 + 15)])
        XCTAssertEqual(SchedulePlanner.problems(s).count, 1)
    }
}
