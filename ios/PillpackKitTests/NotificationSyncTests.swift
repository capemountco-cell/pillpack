import XCTest
@testable import PillpackKit

final class NotificationSyncTests: XCTestCase {
    let c: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        return c
    }()

    func testGroupsSameMinuteAndAddsFollowUps() {
        let a = MedicationSpec(name: "Alpha", schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0)]))
        let b = MedicationSpec(name: "Beta", schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0), DoseTime(hour: 20, minute: 0)]),
                               reminders: ReminderSettings(followUpMinutes: nil))
        let now = LocalDate(year: 2026, month: 12, day: 17).startDate(in: c)
        let plan = NotificationPlanner.plan(medications: [a, b], records: [], now: now, calendar: c, prefs: NotificationPrefs(horizonDays: 1))
        let doses = plan.filter { $0.kind == .dose }
        XCTAssertEqual(doses.count, 2)
        XCTAssertEqual(doses[0].slotIDs.count, 2)
        XCTAssertEqual(doses[0].title, "2 medicines due")
        XCTAssertEqual(doses[0].body, "Alpha and Beta")
        XCTAssertEqual(doses[1].title, "Time for Beta")
        // 08:00 group gets Alpha's 30-minute follow-up; Beta's 20:00 dose has none.
        let follow = plan.filter { $0.kind == .followUp }
        XCTAssertEqual(follow.count, 1)
        XCTAssertEqual(follow[0].fireDate, doses[0].fireDate.addingTimeInterval(1800))
        XCTAssertEqual(Set(plan.map(\.id)).count, plan.count, "identifiers must be unique")
    }

    func testLoggedDosesAreNotScheduledAndSnoozeFires() {
        let med = MedicationSpec(name: "A", schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0), DoseTime(hour: 9, minute: 0)]))
        let day = LocalDate(year: 2026, month: 12, day: 17)
        let now = day.startDate(in: c).addingTimeInterval(7.5 * 3600)
        let occ = ScheduleEngine.occurrences(for: [med], onDayOf: now, calendar: c)
        let taken = DoseRecord(id: occ[0].id, medicationID: med.id, scheduledFor: occ[0].scheduledAt, status: .taken, takenAt: now)
        let snooze = DoseRecord(id: occ[1].id, medicationID: med.id, scheduledFor: occ[1].scheduledAt, status: .snoozed, snoozedUntil: now.addingTimeInterval(600))
        let plan = NotificationPlanner.plan(medications: [med], records: [taken, snooze], now: now, calendar: c, prefs: NotificationPrefs(horizonDays: 1))
        XCTAssertFalse(plan.contains { $0.slotIDs.contains(occ[0].id) })
        let s = plan.first { $0.kind == .snoozed }
        XCTAssertEqual(s?.fireDate, now.addingTimeInterval(600))
        XCTAssertFalse(plan.contains { $0.kind == .dose && $0.slotIDs.contains(occ[1].id) })
    }

    func testBudgetAndRefillReservation() {
        let meds = (0..<6).map { i in
            MedicationSpec(name: "M\(i)", schedule: DoseSchedule(times: [DoseTime(hour: 6 + i, minute: 0), DoseTime(hour: 18, minute: i)]),
                           inventoryEnabled: true)
        }
        let now = LocalDate(year: 2026, month: 12, day: 17).startDate(in: c)
        let low = SupplyForecast(onHand: 2, dailyUsage: 2, daysRemaining: 1, runsOutOn: nil, refillBy: nil, isLow: true, isEmpty: false)
        let plan = NotificationPlanner.plan(medications: meds, records: [], forecasts: [meds[0].id: low], now: now, calendar: c)
        XCTAssertLessThanOrEqual(plan.count, 60)
        XCTAssertEqual(plan.filter { $0.kind == .refill }.count, 1)
        XCTAssertEqual(plan, plan.sorted { $0.fireDate < $1.fireDate || ($0.fireDate == $1.fireDate && $0.id < $1.id) })
    }

    func testHideNames() {
        let med = MedicationSpec(name: "Secret", schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0)]))
        let now = LocalDate(year: 2026, month: 12, day: 17).startDate(in: c)
        let plan = NotificationPlanner.plan(medications: [med], records: [], now: now, calendar: c, prefs: NotificationPrefs(hideNames: true, horizonDays: 1))
        XCTAssertFalse(plan.contains { $0.title.contains("Secret") || $0.body.contains("Secret") })
    }

    func testPostgresDates() {
        let d = PostgresDate.parse("2026-12-17 08:00:00.123456+00")!
        XCTAssertEqual(d.timeIntervalSince1970, 1_797_494_400.123456, accuracy: 1e-5)
        XCTAssertEqual(PostgresDate.parse("2026-12-17T08:00:00Z")!.timeIntervalSince1970, 1_797_494_400)
        XCTAssertEqual(PostgresDate.parse("2026-12-17T13:30:00+05:30")!.timeIntervalSince1970, 1_797_494_400)
        XCTAssertEqual(PostgresDate.parse("2026-12-17T03:00:00-05")!.timeIntervalSince1970, 1_797_494_400)
        XCTAssertNil(PostgresDate.parse("yesterday"))
        XCTAssertEqual(PostgresDate.format(Date(timeIntervalSince1970: 1_797_494_400.5)), "2026-12-17T08:00:00.500Z")
        XCTAssertEqual(PostgresDate.format(Date(timeIntervalSince1970: -1)), "1969-12-31T23:59:59.000Z")
        let now = Date(timeIntervalSince1970: 1_797_494_400.257)
        XCTAssertEqual(PostgresDate.parse(PostgresDate.format(now))!.timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 0.001)
    }

    func testPullDecodingAndOrdering() throws {
        let json = """
        {"tables":{"dose_events":[{"id":"6b1d2c9e-0000-4000-8000-000000000001","amount":1.5,"status":"taken","updated_at":"2026-12-17T08:00:00.1+00:00","deleted_at":null}],
                   "medications":[{"id":"6b1d2c9e-0000-4000-8000-000000000002","name":"A","times":[{"hour":8}]}],
                   "unknown_table":[{}]},
         "cursor":42,"has_more":true}
        """
        let r = try JSONDecoder().decode(PullResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.cursor, 42)
        XCTAssertTrue(r.hasMore)
        XCTAssertEqual(r.orderedTables.map(\.0), [.medications, .doseEvents])
        let row = r.tables["dose_events"]![0]
        XCTAssertEqual(row["amount"]?.doubleValue, 1.5)
        XCTAssertNotNil(row.updatedAt)
        XCTAssertNil(row.deletedAt)
        XCTAssertEqual(row.id, UUID(uuidString: "6B1D2C9E-0000-4000-8000-000000000001"))
    }

    func testPushEncodingAndBatches() throws {
        let row: SyncRow = ["id": .from(UUID()), "updated_at": .from(Date()), "dose_amount": .number(2), "note": .null]
        let data = try JSONEncoder().encode(PushRequest(changes: [.medications: [row], .symptoms: []]))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"medications\""))
        XCTAssertFalse(text.contains("symptoms"))
        XCTAssertTrue(text.contains("\"dose_amount\":2"))
        let resp = try JSONDecoder().decode(PushResponse.self, from: Data(#"{"applied":1,"stale":0,"rejected":[{"table":"dose_events","id":"x","reason":"23505: dup"}]}"#.utf8))
        XCTAssertEqual(resp.rejected.first?.table, "dose_events")

        let many = (0..<1200).map { _ in row }
        let batches = SyncMerge.batches([.doseEvents: many, .medications: [row]], maxRows: 500)
        XCTAssertEqual(batches.count, 3)
        XCTAssertEqual(batches[0][.medications]?.count, 1, "parents go in the first batch")
        XCTAssertEqual(batches.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } }, 1201)
    }

    func testLastWriterWins() {
        let t = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(SyncMerge.decide(localUpdatedAt: nil, localDirty: false, remoteUpdatedAt: t), .applyRemote)
        XCTAssertEqual(SyncMerge.decide(localUpdatedAt: t.addingTimeInterval(5), localDirty: true, remoteUpdatedAt: t), .keepLocal)
        XCTAssertEqual(SyncMerge.decide(localUpdatedAt: t.addingTimeInterval(-5), localDirty: true, remoteUpdatedAt: t), .applyRemote)
        XCTAssertEqual(SyncMerge.decide(localUpdatedAt: t, localDirty: true, remoteUpdatedAt: t), .applyRemote)
        XCTAssertEqual(SyncMerge.decide(localUpdatedAt: t.addingTimeInterval(5), localDirty: false, remoteUpdatedAt: t), .applyRemote)
    }

    func testCSV() {
        var w = CSVWriter(header: ["name", "note"])
        w.append(["Aspirin, 81 mg", "said \"ok\""])
        w.append(["=HYPERLINK(\"x\")", nil])
        w.append(["-5", "-x"])
        XCTAssertEqual(w.text, "name,note\r\n\"Aspirin, 81 mg\",\"said \"\"ok\"\"\"\r\n\"'=HYPERLINK(\"\"x\"\")\",\r\n-5,'-x\r\n")
    }
}
