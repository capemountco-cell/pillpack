import SwiftData
import XCTest
@testable import Pillpack

@MainActor
final class RepositoryTests: XCTestCase {
    var container: ModelContainer!
    var repo: Repository!

    override func setUp() async throws {
        container = try StoreFactory.makeContainer(inMemory: true)
        repo = Repository(context: container.mainContext)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        repo.calendar = cal
    }

    private func addMed(stock: Double? = 30, schedule: DoseSchedule = DoseSchedule(times: [DoseTime(hour: 8, minute: 0)])) -> Medication {
        var d = MedicationDraft()
        d.name = "Testamol"
        d.strength = 10
        d.schedule = schedule
        d.inventoryEnabled = stock != nil
        d.initialStock = stock
        d.startDate = Date().addingTimeInterval(-10 * 86_400)
        return repo.addMedication(d)
    }

    func testAddMedicationCreatesStartingStockAndChange() {
        let m = addMed()
        XCTAssertEqual(repo.onHand(m), 30)
        XCTAssertEqual(repo.changes(for: m.id).count, 1)
        XCTAssertTrue(m.needsSync)
    }

    func testLoggingTwiceIsIdempotent() {
        let m = addMed()
        let slot = UUID()
        let at = Date()
        repo.logDose(medication: m, slotID: slot, scheduledFor: at, status: .taken, at: at)
        repo.logDose(medication: m, slotID: slot, scheduledFor: at, status: .taken, at: at)
        XCTAssertEqual(repo.liveDoseEvents().count, 1)
        XCTAssertEqual(repo.onHand(m), 29)
    }

    func testSkipAfterTakenReturnsStock() {
        let m = addMed()
        let slot = UUID()
        let ev = repo.logDose(medication: m, slotID: slot, scheduledFor: Date(), status: .taken)
        XCTAssertEqual(repo.onHand(m), 29)
        repo.edit(ev, status: .skipped, takenAt: nil, amount: nil, note: "felt sick")
        XCTAssertEqual(repo.onHand(m), 30)
        repo.edit(ev, status: .taken, takenAt: Date(), amount: 2, note: nil)
        XCTAssertEqual(repo.onHand(m), 28)
    }

    func testUndoRemovesRecordAndRestoresStock() {
        let m = addMed()
        let ev = repo.logDose(medication: m, slotID: UUID(), scheduledFor: Date(), status: .taken)
        repo.undo(ev)
        XCTAssertEqual(repo.liveDoseEvents().count, 0)
        XCTAssertEqual(repo.onHand(m), 30)
        // Re-logging the same slot revives the record, not a duplicate.
        repo.logDose(medication: m, slotID: ev.id, scheduledFor: ev.scheduledFor, status: .taken)
        XCTAssertEqual(repo.liveDoseEvents().count, 1)
        XCTAssertEqual(repo.onHand(m), 29)
    }

    func testRefillAndCountAdjustments() {
        let m = addMed()
        repo.addRefill(m, quantity: 30, filledOn: LocalDate(Date(), calendar: repo.calendar), pharmacy: "Corner", rxNumber: nil, cost: nil)
        XCTAssertEqual(repo.onHand(m), 60)
        XCTAssertEqual(repo.refills(for: m.id).count, 1)
        repo.setStock(m, count: 55, note: nil)
        XCTAssertEqual(repo.onHand(m), 55)
        repo.deleteRefill(repo.refills(for: m.id)[0])
        XCTAssertEqual(repo.onHand(m), 25)
    }

    func testScheduleChangeKeepsHistory() {
        let m = addMed(schedule: DoseSchedule(times: [DoseTime(hour: 8, minute: 0)]))
        var d = MedicationDraft(m)
        d.schedule = DoseSchedule(times: [DoseTime(hour: 8, minute: 0), DoseTime(hour: 20, minute: 0)])
        repo.update(m, with: d)
        XCTAssertEqual(m.schedule.times.count, 2)
        XCTAssertEqual(m.scheduleHistory.count, 1)
        XCTAssertEqual(m.scheduleHistory[0].schedule.times.count, 1)
        XCTAssertGreaterThanOrEqual(repo.changes(for: m.id).count, 2)
    }

    func testDeleteTombstonesRelatedRows() {
        let m = addMed()
        repo.logDose(medication: m, slotID: UUID(), scheduledFor: Date(), status: .taken)
        repo.delete(m)
        XCTAssertNotNil(m.deletedAt)
        XCTAssertTrue(repo.medications(includeArchived: true).isEmpty)
        XCTAssertTrue(repo.liveDoseEvents().isEmpty)
    }

    func testJournalSaveReplacesChildren() {
        let e = JournalEntry()
        e.mood = 3
        repo.saveJournal(e, isNew: true, symptoms: [SymptomDraft(name: "Headache", severity: 4)], observations: [ObservationDraft(kind: "weight", value: 70, unit: "kg")])
        XCTAssertEqual(repo.symptoms(entryID: e.id).count, 1)
        XCTAssertEqual(repo.observations(entryID: e.id).count, 1)
        repo.saveJournal(e, isNew: false, symptoms: [], observations: [])
        XCTAssertEqual(repo.symptoms(entryID: e.id).count, 0)
        repo.deleteJournal(e)
        XCTAssertTrue(repo.journalEntries().isEmpty)
    }

    func testEraseAll() {
        _ = addMed()
        repo.eraseAll()
        XCTAssertTrue(repo.all(Medication.self).isEmpty)
        XCTAssertTrue(repo.all(InventoryTransaction.self).isEmpty)
    }
}

@MainActor
final class SyncMappingTests: XCTestCase {
    func testMedicationRowsRoundTrip() throws {
        let container = try StoreFactory.makeContainer(inMemory: true)
        let repo = Repository(context: container.mainContext)
        var d = MedicationDraft()
        d.name = "Roundtrip"
        d.strength = 5
        d.schedule = DoseSchedule(kind: .weekdays, times: [DoseTime(hour: 9, minute: 30)], weekdays: [2, 4, 6])
        d.reminders = ReminderSettings(enabled: true, followUpMinutes: 45, snoozeMinutes: 15, refillReminders: false)
        let m = repo.addMedication(d)
        let rows = m.rows()
        let medRow = try XCTUnwrap(rows[.medications]?.first)
        let schedRow = try XCTUnwrap(rows[.medicationSchedules]?.first)
        let remRow = try XCTUnwrap(rows[.reminderConfigs]?.first)

        let copy = try XCTUnwrap(Medication.make(from: medRow))
        copy.applySchedule(schedRow)
        copy.applyReminders(remRow)
        XCTAssertEqual(copy.id, m.id)
        XCTAssertEqual(copy.name, "Roundtrip")
        XCTAssertEqual(copy.strength, 5)
        XCTAssertEqual(copy.schedule, m.schedule)
        XCTAssertEqual(copy.reminders, m.reminders)
    }
}

@MainActor
final class ReportTests: XCTestCase {
    func testReportRendersPDF() {
        let data = ReportData(options: ReportOptions(), from: Date().addingTimeInterval(-30 * 86_400), to: Date(),
                              medications: [.init(name: "Testamol 10 mg", dose: "1 tablet", schedule: "Every day at 8:00", adherence: "90%", stock: "20 left", notes: nil)],
                              overall: AdherenceSummary(), daily: [(LocalDate(Date(), calendar: .current), 0.9)], doseLog: [],
                              moodAverage: 3.5, energyAverage: nil, symptoms: [], journalNotes: [], insights: [], changes: [])
        let pdf = ReportRenderer.render(data)
        XCTAssertGreaterThan(pdf.count, 1000)
        XCTAssertEqual(String(decoding: pdf.prefix(5), as: UTF8.self), "%PDF-")
    }

    func testCSVEscapesFormulas() {
        var w = CSVWriter(header: ["a"])
        w.append(["=HYPERLINK(\"x\")"])
        XCTAssertFalse(w.text.contains("\n=HYPERLINK"))
    }
}
