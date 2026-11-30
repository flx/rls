import XCTest

final class SchedulePlannerTests: XCTestCase {
    private let settings = ScheduleSettings(onMinute: 18 * 60, offMinute: 21 * 60, windowMinutes: 20, minutesBefore: 5)

    func testOffsetRangeMatchesSpecExample() {
        // "off at 9pm" -> between 8:55 and 9:15
        XCTAssertEqual(settings.offsetRange, -5...15)
    }

    func testOnePerActionPerDayWithinWindow() {
        for _ in 0..<500 {
            let plan = SchedulePlanner.plan(settings)
            XCTAssertEqual(plan.count, 14)
            for action in PowerAction.allCases {
                XCTAssertEqual(Set(plan.filter { $0.action == action }.map(\.baseWeekday)), Set(1...7))
            }
            for f in plan {
                let base = f.action == .on ? settings.onMinute : settings.offMinute
                let delta = f.hour * 60 + f.minute - base
                XCTAssertTrue(settings.offsetRange.contains(delta), "\(f)")
                XCTAssertEqual(f.weekday, f.baseWeekday)
            }
        }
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
        let s = ScheduleSettings(onMinute: 7 * 60, offMinute: 8 * 60, windowMinutes: 0, minutesBefore: 0)
        XCTAssertTrue(SchedulePlanner.plan(s).allSatisfy { $0.minute == 0 })
    }
}
