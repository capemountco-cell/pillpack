import Foundation

/// Sample data used only by UI tests (launch argument -seed) and previews.
enum DemoData {
    @MainActor
    static func seed(_ repo: Repository) {
        var a = MedicationDraft()
        a.name = "Sertraline"
        a.strength = 50
        a.colorHex = "#8FC9F0"
        a.shape = .oval
        a.schedule = DoseSchedule(times: [DoseTime(hour: 8, minute: 0)])
        a.inventoryEnabled = true
        a.initialStock = 28
        a.food = .withFood
        a.startDate = Date().addingTimeInterval(-20 * 86_400)
        _ = repo.addMedication(a)

        var b = MedicationDraft()
        b.name = "Vitamin D"
        b.category = .vitamin
        b.form = .softgel
        b.doseUnit = "capsule"
        b.colorHex = "#F7C873"
        b.schedule = DoseSchedule(times: [DoseTime(hour: 21, minute: 0)])
        b.startDate = Date().addingTimeInterval(-20 * 86_400)
        _ = repo.addMedication(b)

        var c = MedicationDraft()
        c.name = "Ibuprofen"
        c.strength = 200
        c.isPRN = true
        c.isPrescription = false
        _ = repo.addMedication(c)

        let entry = JournalEntry(recordedAt: Date().addingTimeInterval(-3600))
        entry.mood = 4
        entry.energy = 3
        entry.note = "Felt calm today."
        repo.saveJournal(entry, isNew: true, symptoms: [SymptomDraft(name: "Headache", severity: 2)], observations: [])
    }
}
