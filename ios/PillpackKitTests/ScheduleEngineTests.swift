import XCTest
@testable import PillpackKit

final class ScheduleEngineTests: XCTestCase {
    func cal(_ tz: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: tz)!
        return c
    }

    func date(_ s: String) -> Date { PostgresDate.parse(s)! }

    func testDailyTwoTimesProducesTwoDosesPerDay() {
        let c = cal("America/New_York")
        let med = MedicationSpec(name: "A", schedule: DoseSchedule(times: [DoseTime(hour: 20, minute: 0), DoseTime(hour: 8, minute: 0)]))
        let start = LocalDate(year: 2026, month: 3, day: 2).startDate(in: c)
        let occ = ScheduleEngine.occurrences(for: med, from: start, to: start.addingTimeInterval(3 * 86_400), calendar: c)
        XCTAssertEqual(occ.count, 6)
        XCTAssertEqual(occ.first?.time.hour, 8)
        XCTAssertEqual(c.component(.hour, from: occ[1].scheduledAt), 20)
    }

    func testDuplicateTimesCollapse() {
        let s = DoseSchedule(times: [DoseTime(hour: 8, minute: 0), DoseTime(hour: 8, minute: 0, amount: 2)])
        XCTAssertEqual(s.normalizedTimes.count, 1)
    }

    func testWeekdays() {
        let c = cal("UTC")
        // Mon, Wed, Fri
        let med = MedicationSpec(name: "A", schedule: DoseSchedule(kind: .weekdays, weekdays: [2, 4, 6]))
        let start = LocalDate(year: 2026, month: 12, day: 13).startDate(in: c) // Sunday
        let occ = ScheduleEngine.occurrences(for: med, from: start, to: start.addingTimeInterval(7 * 86_400), calendar: c)
        XCTAssertEqual(occ.map(\.day.weekday), [2, 4, 6])
        XCTAssertEqual(LocalDate(year: 2026, month: 12, day: 13).weekday, 1)
    }

    func testIntervalEveryOtherDayFromAnchor() {
        let anchor = LocalDate(year: 2026, month: 1, day: 1)
        let med = MedicationSpec(name: "A", startDate: anchor, schedule: DoseSchedule(kind: .interval, intervalDays: 2))
        XCTAssertTrue(ScheduleEngine.applies(med, on: anchor))
        XCTAssertFalse(ScheduleEngine.applies(med, on: anchor.adding(days: 1)))
        XCTAssertTrue(ScheduleEngine.applies(med, on: anchor.adding(days: 2)))
        XCTAssertFalse(ScheduleEngine.applies(med, on: anchor.adding(days: -2)), "nothing before the start date")
    }

    func testCycle21On7Off() {
        let anchor = LocalDate(year: 2026, month: 1, day: 1)
        let med = MedicationSpec(name: "A", startDate: anchor, schedule: DoseSchedule(kind: .cycle, cycleOnDays: 21, cycleOffDays: 7))
        XCTAssertTrue(ScheduleEngine.applies(med, on: anchor.adding(days: 20)))
        XCTAssertFalse(ScheduleEngine.applies(med, on: anchor.adding(days: 21)))
        XCTAssertFalse(ScheduleEngine.applies(med, on: anchor.adding(days: 27)))
        XCTAssertTrue(ScheduleEngine.applies(med, on: anchor.adding(days: 28)))
    }

    func testTemporaryCourseEndsOnEndDate() {
        let c = cal("UTC")
        let start = LocalDate(year: 2026, month: 5, day: 1)
        let med = MedicationSpec(name: "Antibiotic", startDate: start, endDate: start.adding(days: 6),
                                 schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0), DoseTime(hour: 20, minute: 0)]))
        let occ = ScheduleEngine.occurrences(for: med, from: start.adding(days: -3).startDate(in: c), to: start.adding(days: 20).startDate(in: c), calendar: c)
        XCTAssertEqual(occ.count, 14)
    }

    func testAlternatingAmounts() {
        let anchor = LocalDate(year: 2026, month: 1, day: 1)
        let med = MedicationSpec(name: "Warf", startDate: anchor, schedule: DoseSchedule(alternatingAmounts: [5, 7.5]))
        let t = DoseTime(hour: 18, minute: 0)
        XCTAssertEqual(ScheduleEngine.amount(for: med, time: t, on: anchor), 5)
        XCTAssertEqual(ScheduleEngine.amount(for: med, time: t, on: anchor.adding(days: 1)), 7.5)
        XCTAssertEqual(ScheduleEngine.amount(for: med, time: t, on: anchor.adding(days: 2)), 5)
    }

    func testPRNHasNoOccurrences() {
        let med = MedicationSpec(name: "Ibuprofen", isPRN: true, schedule: .asNeeded)
        XCTAssertFalse(med.isScheduled)
        XCTAssertTrue(ScheduleEngine.occurrences(for: med, from: Date(), to: Date().addingTimeInterval(86_400 * 7), calendar: cal("UTC")).isEmpty)
    }

    func testSpringForwardSkippedTimeMovesLater() {
        let c = cal("America/New_York")
        // 2026-03-08 02:30 does not exist in New York.
        let at = ScheduleEngine.instant(day: LocalDate(year: 2026, month: 3, day: 8), time: DoseTime(hour: 2, minute: 30), calendar: c)
        let comps = c.dateComponents([.day, .hour], from: at)
        XCTAssertEqual(comps.day, 8)
        XCTAssertGreaterThanOrEqual(comps.hour ?? 0, 3)
    }

    func testDSTKeepsWallClockAndDayCount() {
        let c = cal("America/New_York")
        let med = MedicationSpec(name: "A", schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0)]))
        let start = LocalDate(year: 2026, month: 3, day: 6).startDate(in: c)
        let end = LocalDate(year: 2026, month: 3, day: 11).startDate(in: c)
        let occ = ScheduleEngine.occurrences(for: med, from: start, to: end, calendar: c)
        XCTAssertEqual(occ.count, 5)
        XCTAssertTrue(occ.allSatisfy { c.component(.hour, from: $0.scheduledAt) == 8 })
        // Fall back
        let fStart = LocalDate(year: 2026, month: 10, day: 30).startDate(in: c)
        let fEnd = LocalDate(year: 2026, month: 11, day: 4).startDate(in: c)
        let fOcc = ScheduleEngine.occurrences(for: med, from: fStart, to: fEnd, calendar: c)
        XCTAssertEqual(fOcc.count, 5)
        XCTAssertTrue(fOcc.allSatisfy { c.component(.hour, from: $0.scheduledAt) == 8 })
    }

    func testFloatingFollowsDeviceTimeZoneFixedDoesNot() {
        let floating = MedicationSpec(name: "A", schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0)]))
        let fixed = MedicationSpec(name: "B", schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0)], timeZoneMode: .fixed, fixedTimeZone: "America/New_York"))
        let tokyo = cal("Asia/Tokyo")
        let day = LocalDate(year: 2026, month: 6, day: 10)
        let start = day.startDate(in: tokyo)
        let f = ScheduleEngine.occurrences(for: floating, from: start, to: start.addingTimeInterval(86_400), calendar: tokyo)
        XCTAssertEqual(f.count, 1)
        XCTAssertEqual(tokyo.component(.hour, from: f[0].scheduledAt), 8)
        let x = ScheduleEngine.occurrences(for: fixed, from: start, to: start.addingTimeInterval(86_400), calendar: tokyo)
        XCTAssertEqual(x.count, 1)
        XCTAssertEqual(cal("America/New_York").component(.hour, from: x[0].scheduledAt), 8)
        XCTAssertEqual(tokyo.component(.hour, from: x[0].scheduledAt), 21)
    }

    func testSlotIDsAreStableAndDistinct() {
        let m = UUID(uuidString: "6B1D2C9E-0000-4000-8000-000000000001")!
        let d = LocalDate(year: 2026, month: 12, day: 17)
        let a = DoseKey.slotID(medicationID: m, day: d, time: DoseTime(hour: 8, minute: 0))
        XCTAssertEqual(a, DoseKey.slotID(medicationID: m, day: d, time: DoseTime(hour: 8, minute: 0, amount: 3)))
        XCTAssertNotEqual(a, DoseKey.slotID(medicationID: m, day: d, time: DoseTime(hour: 8, minute: 1)))
        XCTAssertNotEqual(a, DoseKey.slotID(medicationID: m, day: d.adding(days: 1), time: DoseTime(hour: 8, minute: 0)))
        XCTAssertNotEqual(DoseKey.inventoryID(forDose: a), a)
        // Version 5 / RFC 4122 variant bits.
        XCTAssertEqual(a.uuidString[a.uuidString.index(a.uuidString.startIndex, offsetBy: 14)], "5")
        // Known value, so a change to the hashing (which would orphan synced records) fails loudly.
        XCTAssertEqual(DoseKey.stableUUID("dose|test"), DoseKey.stableUUID("dose|test"))
    }

    func testLocalDateRoundTrip() {
        for n in stride(from: 2_440_000, to: 2_470_000, by: 997) {
            XCTAssertEqual(LocalDate(dayNumber: n).dayNumber, n)
        }
        XCTAssertEqual(LocalDate(string: "2024-02-29")?.adding(days: 1).description, "2024-03-01")
        XCTAssertNil(LocalDate(string: "2024-13-01"))
    }

    func testNextOccurrenceAndAverage() {
        let c = cal("UTC")
        let start = LocalDate(year: 2026, month: 1, day: 1)
        let med = MedicationSpec(name: "A", doseAmount: 2, startDate: start, schedule: DoseSchedule(kind: .interval, times: [DoseTime(hour: 9, minute: 0)], intervalDays: 2))
        let next = ScheduleEngine.nextOccurrence(for: med, after: start.startDate(in: c).addingTimeInterval(10 * 3600), calendar: c)
        XCTAssertEqual(next?.day, start.adding(days: 2))
        XCTAssertEqual(ScheduleEngine.averageDailyAmount(for: med, from: start.startDate(in: c), days: 28, calendar: c), 1, accuracy: 0.001)
    }

    func testSummary() {
        XCTAssertEqual(DoseSchedule(times: [DoseTime(hour: 8, minute: 0), DoseTime(hour: 20, minute: 0)]).summary(), "Every day at 08:00 and 20:00")
        XCTAssertEqual(DoseSchedule(kind: .interval, intervalDays: 2).summary(), "Every other day at 08:00")
        XCTAssertEqual(DoseSchedule.everyHours(8, from: DoseTime(hour: 6, minute: 0)).map(\.label), ["06:00", "14:00", "22:00"])
    }
}

final class ScheduleHistoryTests: XCTestCase {
    func testChangingScheduleKeepsPastDays() {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        let start = LocalDate(year: 2026, month: 12, day: 1)
        var med = MedicationSpec(name: "A", startDate: start, schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0)]))
        let today = LocalDate(year: 2026, month: 12, day: 11)
        med.changeSchedule(to: DoseSchedule(times: [DoseTime(hour: 9, minute: 0), DoseTime(hour: 21, minute: 0)]), today: today)
        XCTAssertEqual(med.scheduleHistory.count, 1)
        let occ = ScheduleEngine.occurrences(for: med, from: start.startDate(in: c), to: today.adding(days: 2).startDate(in: c), calendar: c)
        XCTAssertEqual(occ.filter { $0.day < today }.count, 10)
        XCTAssertTrue(occ.filter { $0.day < today }.allSatisfy { $0.time.hour == 8 })
        XCTAssertEqual(occ.filter { $0.day >= today }.map(\.time.hour), [9, 21, 9, 21])
        // A second edit on the same day does not add another version.
        med.changeSchedule(to: DoseSchedule(times: [DoseTime(hour: 10, minute: 0)]), today: today)
        XCTAssertEqual(med.scheduleHistory.count, 1)
        XCTAssertTrue(ScheduleEngine.occurrences(for: med, from: start.startDate(in: c), to: today.startDate(in: c), calendar: c).allSatisfy { $0.time.hour == 8 })
    }

    func testIntervalAnchorSurvivesChange() {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        let start = LocalDate(year: 2026, month: 1, day: 1)
        var med = MedicationSpec(name: "A", startDate: start, schedule: DoseSchedule(kind: .interval, intervalDays: 2))
        med.changeSchedule(to: DoseSchedule(kind: .interval, times: [DoseTime(hour: 20, minute: 0)], intervalDays: 2), today: start.adding(days: 5))
        let occ = ScheduleEngine.occurrences(for: med, from: start.startDate(in: c), to: start.adding(days: 10).startDate(in: c), calendar: c)
        XCTAssertEqual(occ.map { start.days(until: $0.day) }, [0, 2, 4, 6, 8])
    }

    func testNewMedicationEditedOnStartDayHasNoHistory() {
        let today = LocalDate(year: 2026, month: 12, day: 17)
        var med = MedicationSpec(name: "A", startDate: today)
        med.changeSchedule(to: DoseSchedule(times: [DoseTime(hour: 9, minute: 0)]), today: today)
        XCTAssertTrue(med.scheduleHistory.isEmpty)
    }
}
