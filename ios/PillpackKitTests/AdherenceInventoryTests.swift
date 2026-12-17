import XCTest
@testable import PillpackKit

final class AdherenceInventoryTests: XCTestCase {
    let c: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    func occ(_ at: Date, med: UUID = UUID()) -> DoseOccurrence {
        DoseOccurrence(id: UUID(), medicationID: med, scheduledAt: at, day: LocalDate(at, calendar: c), time: DoseTime(hour: 8, minute: 0), amount: 1)
    }

    func testStates() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let o = occ(t)
        XCTAssertEqual(AdherenceEngine.state(of: o, record: nil, now: t.addingTimeInterval(-60)), .upcoming)
        XCTAssertEqual(AdherenceEngine.state(of: o, record: nil, now: t.addingTimeInterval(3600)), .due)
        XCTAssertEqual(AdherenceEngine.state(of: o, record: nil, now: t.addingTimeInterval(5 * 3600)), .missed)
        let taken = DoseRecord(id: o.id, medicationID: o.medicationID, scheduledFor: t, status: .taken, takenAt: t.addingTimeInterval(1800))
        XCTAssertEqual(AdherenceEngine.state(of: o, record: taken, now: t), .taken(at: t.addingTimeInterval(1800), onTime: true))
        let late = DoseRecord(id: o.id, medicationID: o.medicationID, scheduledFor: t, status: .taken, takenAt: t.addingTimeInterval(7200))
        XCTAssertEqual(AdherenceEngine.state(of: o, record: late, now: t), .taken(at: t.addingTimeInterval(7200), onTime: false))
        let snoozed = DoseRecord(id: o.id, medicationID: o.medicationID, scheduledFor: t, status: .snoozed, snoozedUntil: t.addingTimeInterval(600))
        XCTAssertEqual(AdherenceEngine.state(of: o, record: snoozed, now: t.addingTimeInterval(60)), .snoozed(until: t.addingTimeInterval(600)))
        XCTAssertEqual(AdherenceEngine.state(of: o, record: snoozed, now: t.addingTimeInterval(700)), .due)
        // A deleted (corrected) record no longer counts.
        var deleted = taken
        deleted.isDeleted = true
        XCTAssertEqual(AdherenceEngine.state(of: o, record: deleted, now: t.addingTimeInterval(5 * 3600)), .missed)
    }

    func testSummaryExcludesPendingFromRate() {
        var s = AdherenceSummary()
        s.add(.taken(at: Date(), onTime: true))
        s.add(.taken(at: Date(), onTime: false))
        s.add(.skipped)
        s.add(.missed)
        s.add(.upcoming)
        s.add(.due)
        XCTAssertEqual(s.rate, 0.5)
        XCTAssertEqual(s.onTimeRate, 0.5)
        XCTAssertEqual(s.pending, 2)
        XCTAssertNil(AdherenceSummary().rate)
    }

    func testResolveAndBreakdowns() {
        let med = MedicationSpec(name: "A", schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0), DoseTime(hour: 21, minute: 0)]))
        let start = LocalDate(year: 2026, month: 12, day: 1).startDate(in: c)
        let occ = ScheduleEngine.occurrences(for: med, from: start, to: start.addingTimeInterval(4 * 86_400), calendar: c)
        // Take every morning dose, miss the evening ones.
        let recs = occ.filter { $0.time.hour == 8 }.map {
            DoseRecord(id: $0.id, medicationID: med.id, scheduledFor: $0.scheduledAt, status: .taken, takenAt: $0.scheduledAt)
        }
        let resolved = AdherenceEngine.resolve(occ, records: recs, now: start.addingTimeInterval(10 * 86_400))
        let s = AdherenceEngine.summarize(resolved)
        XCTAssertEqual(s.taken, 4)
        XCTAssertEqual(s.missed, 4)
        let parts = AdherenceEngine.byDayPart(resolved)
        XCTAssertEqual(parts[.morning]?.rate, 1)
        XCTAssertEqual(parts[.evening]?.rate, 0)
        XCTAssertEqual(AdherenceEngine.byDay(resolved).count, 4)
        XCTAssertEqual(AdherenceEngine.byMedication(resolved)[med.id]?.total, 8)
    }

    func testStreak() {
        let today = LocalDate(year: 2026, month: 12, day: 17)
        var full = AdherenceSummary(); full.add(.taken(at: Date(), onTime: true))
        var bad = AdherenceSummary(); bad.add(.missed)
        var pending = AdherenceSummary(); pending.add(.upcoming)
        let days: [LocalDate: AdherenceSummary] = [
            today: pending,
            today.adding(days: -1): full,
            today.adding(days: -2): full,
            // -3 nothing scheduled (every-other-day medicine)
            today.adding(days: -4): full,
            today.adding(days: -5): bad,
        ]
        XCTAssertEqual(AdherenceEngine.currentStreak(byDay: days, today: today), 3)
    }

    func testLedgerOnHandAndCorrections() {
        let med = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var ledger = [
            InventoryEntry(medicationID: med, delta: 30, kind: .initial, occurredAt: now.addingTimeInterval(-10 * 86_400)),
            InventoryEntry(medicationID: med, delta: -1, kind: .dose, occurredAt: now.addingTimeInterval(-86_400)),
            InventoryEntry(medicationID: med, delta: -1, kind: .dose, occurredAt: now),
            InventoryEntry(medicationID: UUID(), delta: -5, kind: .dose, occurredAt: now),
        ]
        XCTAssertEqual(InventoryEngine.onHand(ledger, medicationID: med), 28)
        // Undoing a dose soft-deletes its ledger row; the total recalculates.
        ledger[2].isDeleted = true
        XCTAssertEqual(InventoryEngine.onHand(ledger, medicationID: med), 29)
        XCTAssertEqual(InventoryEngine.adjustment(toCount: 24, ledger: ledger, medicationID: med), -5)
        let rec = DoseRecord(id: UUID(), medicationID: med, scheduledFor: now, status: .taken, takenAt: now, amount: 2)
        XCTAssertEqual(InventoryEngine.ledgerDelta(for: rec, defaultAmount: 1), -2)
        var skipped = rec; skipped.status = .skipped
        XCTAssertNil(InventoryEngine.ledgerDelta(for: skipped, defaultAmount: 1))
        XCTAssertEqual(InventoryEngine.dosesRemaining(onHand: 7, doseAmount: 2), 3)
    }

    func testForecastAndLowStock() {
        let now = LocalDate(year: 2026, month: 12, day: 1).startDate(in: c)
        let med = MedicationSpec(name: "A", schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0), DoseTime(hour: 20, minute: 0)]),
                                 inventoryEnabled: true, lowStockDays: 7)
        let ledger = [InventoryEntry(medicationID: med.id, delta: 20, kind: .initial, occurredAt: now)]
        let f = InventoryEngine.forecast(for: med, ledger: ledger, now: now, calendar: c)
        XCTAssertEqual(f.dailyUsage, 2, accuracy: 0.001)
        XCTAssertEqual(f.daysRemaining ?? 0, 10, accuracy: 0.001)
        XCTAssertFalse(f.isLow)
        let low = InventoryEngine.forecast(for: med, ledger: ledger + [InventoryEntry(medicationID: med.id, delta: -8, kind: .adjustment, occurredAt: now)], now: now, calendar: c)
        XCTAssertTrue(low.isLow)
        // Schedule change (once a day) recalculates the forecast from the same ledger.
        var once = med
        once.schedule.times = [DoseTime(hour: 8, minute: 0)]
        XCTAssertEqual(InventoryEngine.forecast(for: once, ledger: ledger, now: now, calendar: c).daysRemaining ?? 0, 20, accuracy: 0.001)
    }

    func testPRNForecastUsesHistory() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let med = MedicationSpec(name: "PRN", isPRN: true, schedule: .asNeeded, inventoryEnabled: true)
        var ledger = [InventoryEntry(medicationID: med.id, delta: 40, kind: .initial, occurredAt: now.addingTimeInterval(-40 * 86_400))]
        for i in 0..<15 { ledger.append(InventoryEntry(medicationID: med.id, delta: -2, kind: .dose, occurredAt: now.addingTimeInterval(-Double(i) * 86_400))) }
        let f = InventoryEngine.forecast(for: med, ledger: ledger, now: now, calendar: c)
        XCTAssertEqual(f.dailyUsage, 1, accuracy: 0.001)
        XCTAssertEqual(f.onHand, 10)
        XCTAssertEqual(f.daysRemaining ?? 0, 10, accuracy: 0.001)
    }

    func testCourseEndingBeforeStockRunsOutIsNotLow() {
        let start = LocalDate(year: 2026, month: 12, day: 1)
        let now = start.startDate(in: c)
        let med = MedicationSpec(name: "Course", startDate: start, endDate: start.adding(days: 4),
                                 schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0)]), inventoryEnabled: true, lowStockDays: 7)
        let ledger = [InventoryEntry(medicationID: med.id, delta: 5, kind: .initial, occurredAt: now)]
        XCTAssertFalse(InventoryEngine.forecast(for: med, ledger: ledger, now: now, calendar: c).isLow)
    }
}
