import Foundation
import SwiftData

enum StoreFactory {
    static let fileName = "Pillpack.store"

    /// The on-device database. Lives in the App Group (so widgets and intents can share the data)
    /// with file protection "until first unlock" so reminders and widgets work on a locked phone.
    static func makeContainer(inMemory: Bool) throws -> ModelContainer {
        let schema = Schema(PillpackSchema.models)
        if inMemory {
            return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        }
        let url = AppGroup.containerURL.appendingPathComponent(fileName)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                   ofItemAtPath: url.path + suffix)
        }
        return container
    }
}

/// Everything the user can change goes through here, so dose records, the inventory ledger and the
/// change history always stay consistent, and every edit is queued for sync.
@MainActor
final class Repository {
    let context: ModelContext
    var calendar: Calendar = .current

    init(context: ModelContext) {
        self.context = context
    }

    func save() {
        do { try context.save() } catch { print("Pillpack: save failed (\(type(of: error)))") }
    }

    // MARK: Reads

    func all<T: PersistentModel>(_ type: T.Type) -> [T] {
        (try? context.fetch(FetchDescriptor<T>())) ?? []
    }

    func medications(includeArchived: Bool = false) -> [Medication] {
        all(Medication.self)
            .filter { $0.deletedAt == nil && (includeArchived || $0.archivedAt == nil) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func medication(_ id: UUID) -> Medication? {
        var d = FetchDescriptor<Medication>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return (try? context.fetch(d))?.first
    }

    func doseEvent(_ id: UUID) -> DoseEvent? {
        var d = FetchDescriptor<DoseEvent>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return (try? context.fetch(d))?.first
    }

    func inventoryTransaction(_ id: UUID) -> InventoryTransaction? {
        var d = FetchDescriptor<InventoryTransaction>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return (try? context.fetch(d))?.first
    }

    func liveDoseEvents() -> [DoseEvent] { all(DoseEvent.self).filter { $0.deletedAt == nil } }

    func records(from: Date, to: Date) -> [DoseRecord] {
        all(DoseEvent.self).compactMap { e in
            guard e.deletedAt == nil else { return nil }
            let d = e.scheduledFor ?? e.takenAt ?? e.loggedAt
            return d >= from.addingTimeInterval(-86_400) && d <= to.addingTimeInterval(86_400) ? e.record : nil
        }
    }

    func ledger(for medicationID: UUID? = nil) -> [InventoryEntry] {
        all(InventoryTransaction.self).filter { medicationID == nil || $0.medicationID == medicationID }.map(\.entry)
    }

    func onHand(_ med: Medication) -> Double { InventoryEngine.onHand(ledger(for: med.id), medicationID: med.id) }

    func forecast(_ med: Medication, now: Date = Date()) -> SupplyForecast {
        InventoryEngine.forecast(for: med.spec, ledger: ledger(for: med.id), now: now, calendar: calendar)
    }

    func journalEntries() -> [JournalEntry] {
        all(JournalEntry.self).filter { $0.deletedAt == nil }.sorted { $0.recordedAt > $1.recordedAt }
    }

    func symptoms(entryID: UUID? = nil) -> [Symptom] {
        all(Symptom.self).filter { $0.deletedAt == nil && (entryID == nil || $0.entryID == entryID) }
    }

    func observations(entryID: UUID? = nil) -> [HealthObservation] {
        all(HealthObservation.self).filter { $0.deletedAt == nil && (entryID == nil || $0.entryID == entryID) }
    }

    func changes(for medicationID: UUID) -> [MedicationChange] {
        all(MedicationChange.self).filter { $0.medicationID == medicationID && $0.deletedAt == nil }.sorted { $0.changedAt > $1.changedAt }
    }

    func refills(for medicationID: UUID) -> [Refill] {
        all(Refill.self).filter { $0.medicationID == medicationID && $0.deletedAt == nil }.sorted { $0.filledOnString > $1.filledOnString }
    }

    // MARK: Doses

    /// Logs (or re-logs) a dose. Scheduled doses use their deterministic slot ID, so tapping twice,
    /// logging from a widget and the app, or syncing from two devices never creates duplicates.
    @discardableResult
    func logDose(medication med: Medication, slotID: UUID?, scheduledFor: Date?, status: DoseStatus,
                 at time: Date = Date(), amount: Double? = nil, snoozeMinutes: Int? = nil, source: DoseSource = .app) -> DoseEvent {
        let now = Date()
        let id = slotID ?? UUID()
        let event: DoseEvent
        if let existing = doseEvent(id) {
            event = existing
        } else {
            event = DoseEvent(id: id, medicationID: med.id, scheduledFor: scheduledFor, status: status, amount: nil, takenAt: nil, source: source, now: now)
            context.insert(event)
        }
        event.medicationID = med.id
        event.scheduledFor = scheduledFor
        event.status = status
        event.amount = amount ?? event.amount ?? med.doseAmount
        event.takenAt = status == .taken ? time : nil
        event.snoozedUntil = status == .snoozed ? now.addingTimeInterval(Double(snoozeMinutes ?? med.reminders.snoozeMinutes) * 60) : nil
        event.sourceRaw = source.rawValue
        event.loggedAt = now
        event.deletedAt = nil
        event.touch(now)
        reconcileInventory(for: event, medication: med)
        save()
        return event
    }

    /// Corrects an existing record (time, amount or status). The ledger follows automatically.
    func edit(_ event: DoseEvent, status: DoseStatus, takenAt: Date?, amount: Double?, note: String?) {
        event.status = status
        event.takenAt = status == .taken ? (takenAt ?? event.takenAt ?? Date()) : nil
        if status != .snoozed { event.snoozedUntil = nil }
        event.amount = amount
        event.note = note?.isEmpty == true ? nil : note
        event.touch()
        if let med = medication(event.medicationID) { reconcileInventory(for: event, medication: med) }
        save()
    }

    /// Removes a record (the slot goes back to due/missed). Its stock comes back too.
    func undo(_ event: DoseEvent) {
        event.deletedAt = Date()
        event.touch()
        if let med = medication(event.medicationID) { reconcileInventory(for: event, medication: med) }
        save()
    }

    /// One ledger row per dose with a deterministic ID: taken -> stock out; anything else -> no row.
    func reconcileInventory(for event: DoseEvent, medication med: Medication) {
        let invID = DoseKey.inventoryID(forDose: event.id)
        let existing = inventoryTransaction(invID)
        let shouldCount = med.inventoryEnabled && event.deletedAt == nil && event.status == .taken
        if shouldCount {
            let delta = -(event.amount ?? med.doseAmount)
            let tx = existing ?? {
                let t = InventoryTransaction(id: invID, medicationID: med.id, delta: delta, kind: .dose, occurredAt: event.takenAt ?? Date())
                context.insert(t)
                return t
            }()
            if tx.delta != delta || tx.deletedAt != nil || existing == nil || tx.occurredAt != (event.takenAt ?? tx.occurredAt) {
                tx.delta = delta
                tx.doseEventID = event.id
                tx.occurredAt = event.takenAt ?? tx.occurredAt
                tx.deletedAt = nil
                tx.touch()
            }
        } else if let tx = existing, tx.deletedAt == nil {
            tx.deletedAt = Date()
            tx.touch()
        }
    }

    // MARK: Medications

    func addMedication(_ draft: MedicationDraft) -> Medication {
        let med = Medication(name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines))
        context.insert(med)
        draft.apply(to: med)
        if draft.isPRN { med.schedule = .asNeeded }
        if med.schedule.anchorDate == nil, [ScheduleKind.interval, ScheduleKind.cycle].contains(med.schedule.kind) {
            var s = med.schedule
            s.anchorDate = med.startDate ?? LocalDate(Date(), calendar: calendar)
            med.schedule = s
        }
        if let stock = draft.initialStock, stock > 0, med.inventoryEnabled {
            let t = InventoryTransaction(medicationID: med.id, delta: stock, kind: .initial, occurredAt: Date())
            t.note = "Starting count"
            context.insert(t)
        }
        context.insert(MedicationChange(medicationID: med.id, summary: "Added \(med.name) (\(med.doseText), \(med.spec.schedule.summary()))"))
        med.touch()
        save()
        return med
    }

    func update(_ med: Medication, with draft: MedicationDraft) {
        let before = MedicationDraft(med)
        let today = LocalDate(Date(), calendar: calendar)
        var spec = med.spec
        var newSchedule = draft.isPRN ? DoseSchedule.asNeeded : draft.schedule
        if newSchedule.anchorDate == nil, [ScheduleKind.interval, ScheduleKind.cycle].contains(newSchedule.kind) { newSchedule.anchorDate = today }
        if newSchedule != spec.schedule {
            spec.changeSchedule(to: newSchedule, today: today)
            med.scheduleHistory = spec.scheduleHistory
        }
        draft.apply(to: med)
        med.schedule = newSchedule
        let summary = draft.changeSummary(from: before)
        if !summary.isEmpty { context.insert(MedicationChange(medicationID: med.id, summary: summary)) }
        med.touch()
        save()
    }

    func setArchived(_ med: Medication, _ archived: Bool) {
        med.archivedAt = archived ? Date() : nil
        context.insert(MedicationChange(medicationID: med.id, summary: archived ? "Stopped \(med.name)" : "Restarted \(med.name)"))
        med.touch()
        save()
    }

    /// Deletes a medication and everything recorded for it (on this device and, after sync, the cloud).
    func delete(_ med: Medication) {
        let now = Date()
        med.deletedAt = now
        med.touch(now)
        for e in all(DoseEvent.self) where e.medicationID == med.id && e.deletedAt == nil { e.deletedAt = now; e.touch(now) }
        for t in all(InventoryTransaction.self) where t.medicationID == med.id && t.deletedAt == nil { t.deletedAt = now; t.touch(now) }
        for r in all(Refill.self) where r.medicationID == med.id && r.deletedAt == nil { r.deletedAt = now; r.touch(now) }
        for c in all(MedicationChange.self) where c.medicationID == med.id && c.deletedAt == nil { c.deletedAt = now; c.touch(now) }
        for s in all(Symptom.self) where s.suspectedMedicationID == med.id { s.suspectedMedicationID = nil; s.touch(now) }
        save()
    }

    // MARK: Inventory

    func addRefill(_ med: Medication, quantity: Double, filledOn: LocalDate, pharmacy: String?, rxNumber: String?, cost: Double?) {
        let refill = Refill(medicationID: med.id, quantity: quantity, filledOn: filledOn)
        refill.pharmacyName = pharmacy?.isEmpty == true ? nil : pharmacy
        refill.rxNumber = rxNumber?.isEmpty == true ? nil : rxNumber
        refill.cost = cost
        context.insert(refill)
        let tx = InventoryTransaction(id: DoseKey.inventoryID(forRefill: refill.id), medicationID: med.id, delta: quantity, kind: .refill, occurredAt: Date())
        tx.refillID = refill.id
        context.insert(tx)
        if !med.inventoryEnabled { med.inventoryEnabled = true }
        if let r = med.refillsRemaining, r > 0 { med.refillsRemaining = r - 1 }
        med.touch()
        save()
    }

    func deleteRefill(_ refill: Refill) {
        refill.deletedAt = Date()
        refill.touch()
        if let tx = inventoryTransaction(DoseKey.inventoryID(forRefill: refill.id)), tx.deletedAt == nil {
            tx.deletedAt = Date()
            tx.touch()
        }
        save()
    }

    /// "I counted N left": records the difference as an adjustment, keeping the full history.
    func setStock(_ med: Medication, count: Double, note: String?) {
        let delta = InventoryEngine.adjustment(toCount: count, ledger: ledger(for: med.id), medicationID: med.id)
        guard abs(delta) > 0.0001 else { return }
        let tx = InventoryTransaction(medicationID: med.id, delta: delta, kind: .adjustment, occurredAt: Date())
        tx.note = note ?? "Counted \(count.cleanString)"
        context.insert(tx)
        save()
    }

    // MARK: Journal

    func saveJournal(_ entry: JournalEntry, isNew: Bool, symptoms: [SymptomDraft], observations: [ObservationDraft]) {
        if isNew { context.insert(entry) }
        entry.touch()
        let now = Date()
        // Replace child rows: tombstone removed ones, upsert the rest.
        let keepS = Set(symptoms.map(\.id))
        for s in self.symptoms(entryID: entry.id) where !keepS.contains(s.id) { s.deletedAt = now; s.touch(now) }
        for d in symptoms where !d.name.trimmingCharacters(in: .whitespaces).isEmpty {
            let s = all(Symptom.self).first { $0.id == d.id } ?? {
                let n = Symptom(id: d.id, entryID: entry.id, name: d.name, severity: d.severity, recordedAt: entry.recordedAt)
                context.insert(n)
                return n
            }()
            s.name = d.name
            s.severity = d.severity
            s.suspectedMedicationID = d.suspectedMedicationID
            s.isSideEffect = d.suspectedMedicationID != nil
            s.recordedAt = entry.recordedAt
            s.deletedAt = nil
            s.touch(now)
        }
        let keepO = Set(observations.map(\.id))
        for o in self.observations(entryID: entry.id) where !keepO.contains(o.id) { o.deletedAt = now; o.touch(now) }
        for d in observations {
            guard let v = d.value else { continue }
            let o = all(HealthObservation.self).first { $0.id == d.id } ?? {
                let n = HealthObservation(id: d.id, entryID: entry.id, kind: d.kind, value: v, unit: d.unit, recordedAt: entry.recordedAt)
                context.insert(n)
                return n
            }()
            o.kind = d.kind
            o.value = v
            o.unit = d.unit
            o.recordedAt = entry.recordedAt
            o.deletedAt = nil
            o.touch(now)
        }
        save()
    }

    func deleteJournal(_ entry: JournalEntry) {
        let now = Date()
        entry.deletedAt = now
        entry.touch(now)
        for s in symptoms(entryID: entry.id) { s.deletedAt = now; s.touch(now) }
        for o in observations(entryID: entry.id) { o.deletedAt = now; o.touch(now) }
        save()
    }

    func recordConsent(kind: String, granted: Bool, version: String) {
        context.insert(Consent(kind: kind, granted: granted, policyVersion: version))
        save()
    }

    /// Wipes the local database (after the cloud copy is deleted, or on request).
    func eraseAll() {
        try? context.delete(model: InventoryTransaction.self)
        try? context.delete(model: Symptom.self)
        try? context.delete(model: HealthObservation.self)
        try? context.delete(model: DoseEvent.self)
        try? context.delete(model: Refill.self)
        try? context.delete(model: MedicationChange.self)
        try? context.delete(model: JournalEntry.self)
        try? context.delete(model: Medication.self)
        try? context.delete(model: GeneratedInsight.self)
        try? context.delete(model: Consent.self)
        save()
    }
}

// MARK: - Drafts (edited in forms, applied on save)

struct MedicationDraft: Equatable {
    var name = ""
    var brandName = ""
    var genericName = ""
    var rxcui: String?
    var ndc: String?
    var form: MedicationForm = .tablet
    var category: MedicationCategory = .medication
    var strength: Double?
    var strengthUnit = "mg"
    var doseAmount: Double = 1
    var doseUnit = "tablet"
    var shape: PillShape = .round
    var colorHex = "#FFFFFF"
    var secondaryColorHex: String?
    var imprint = ""
    var isPrescription = true
    var isPRN = false
    var prescriber = ""
    var pharmacyName = ""
    var pharmacyPhone = ""
    var rxNumber = ""
    var instructions = ""
    var food: FoodInstruction = .none
    var notes = ""
    var startDate: Date = Date()
    var hasEndDate = false
    var endDate: Date = Date().addingTimeInterval(7 * 86_400)
    var inventoryEnabled = false
    var initialStock: Double?
    var lowStockDays = 7
    var hasPrescriptionExpiry = false
    var prescriptionExpires: Date = Date().addingTimeInterval(365 * 86_400)
    var refillsRemaining: Int?
    var schedule = DoseSchedule()
    var reminders = ReminderSettings()
    /// Where the name came from, shown on the confirm step ("RxNorm", "Barcode", "Label scan", "Typed").
    var source = "Typed"

    init() {}

    init(_ m: Medication) {
        name = m.name
        brandName = m.brandName ?? ""
        genericName = m.genericName ?? ""
        rxcui = m.rxcui
        ndc = m.ndc
        form = m.form
        category = m.category
        strength = m.strength
        strengthUnit = m.strengthUnit ?? "mg"
        doseAmount = m.doseAmount
        doseUnit = m.doseUnit
        shape = m.shape
        colorHex = m.colorHex
        secondaryColorHex = m.secondaryColorHex
        imprint = m.imprint ?? ""
        isPrescription = m.isPrescription
        isPRN = m.isPRN
        prescriber = m.prescriber ?? ""
        pharmacyName = m.pharmacyName ?? ""
        pharmacyPhone = m.pharmacyPhone ?? ""
        rxNumber = m.rxNumber ?? ""
        instructions = m.instructions ?? ""
        food = m.food
        notes = m.notes ?? ""
        let cal = Calendar.current
        startDate = m.startDate?.startDate(in: cal) ?? m.createdAt
        hasEndDate = m.endDate != nil
        endDate = m.endDate?.startDate(in: cal) ?? Date().addingTimeInterval(7 * 86_400)
        inventoryEnabled = m.inventoryEnabled
        lowStockDays = m.lowStockDays
        hasPrescriptionExpiry = m.prescriptionExpires != nil
        prescriptionExpires = m.prescriptionExpires?.startDate(in: cal) ?? Date().addingTimeInterval(365 * 86_400)
        refillsRemaining = m.refillsRemaining
        schedule = m.isPRN ? DoseSchedule() : m.schedule
        reminders = m.reminders
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && doseAmount > 0 &&
            (isPRN || !schedule.normalizedTimes.isEmpty) &&
            (schedule.kind != .weekdays || isPRN || !schedule.weekdays.isEmpty) &&
            (!hasEndDate || endDate >= Calendar.current.startOfDay(for: startDate))
    }

    func apply(to m: Medication) {
        let cal = Calendar.current
        func opt(_ s: String) -> String? { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
        m.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        m.brandName = opt(brandName)
        m.genericName = opt(genericName)
        m.rxcui = rxcui
        m.ndc = ndc
        m.form = form
        m.category = category
        m.strength = strength
        m.strengthUnit = strength == nil ? nil : strengthUnit
        m.doseAmount = max(0.001, doseAmount)
        m.doseUnit = doseUnit
        m.shape = shape
        m.colorHex = colorHex
        m.secondaryColorHex = secondaryColorHex
        m.imprint = opt(imprint)
        m.isPrescription = isPrescription
        m.isPRN = isPRN
        m.prescriber = opt(prescriber)
        m.pharmacyName = opt(pharmacyName)
        m.pharmacyPhone = opt(pharmacyPhone)
        m.rxNumber = opt(rxNumber)
        m.instructions = opt(instructions)
        m.food = food
        m.notes = opt(notes)
        m.startDate = LocalDate(startDate, calendar: cal)
        m.endDate = hasEndDate ? LocalDate(endDate, calendar: cal) : nil
        m.inventoryEnabled = inventoryEnabled
        m.lowStockDays = lowStockDays
        m.prescriptionExpires = hasPrescriptionExpiry ? LocalDate(prescriptionExpires, calendar: cal) : nil
        m.refillsRemaining = refillsRemaining
        m.schedule = isPRN ? .asNeeded : schedule
        m.reminders = reminders
    }

    /// A short, human description of what changed (kept as the medication's change history).
    func changeSummary(from old: MedicationDraft) -> String {
        var parts: [String] = []
        if old.name != name { parts.append("Renamed from \(old.name) to \(name)") }
        if old.strength != strength || old.strengthUnit != strengthUnit {
            parts.append("Strength \(old.strength.map { "\($0.cleanString) \(old.strengthUnit)" } ?? "unset") → \(strength.map { "\($0.cleanString) \(strengthUnit)" } ?? "unset")")
        }
        if old.doseAmount != doseAmount || old.doseUnit != doseUnit {
            parts.append("Dose \(old.doseAmount.cleanString) \(old.doseUnit) → \(doseAmount.cleanString) \(doseUnit)")
        }
        if old.isPRN != isPRN || old.schedule != schedule {
            let a = old.isPRN ? "As needed" : old.schedule.summary()
            let b = isPRN ? "As needed" : schedule.summary()
            if a != b { parts.append("Schedule \(a) → \(b)") }
        }
        if old.hasEndDate != hasEndDate || (hasEndDate && LocalDate(old.endDate, calendar: .current) != LocalDate(endDate, calendar: .current)) {
            parts.append(hasEndDate ? "Ends \(LocalDate(endDate, calendar: .current))" : "No end date")
        }
        return parts.joined(separator: "; ")
    }
}

struct SymptomDraft: Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var severity = 3
    var suspectedMedicationID: UUID?
}

struct ObservationDraft: Identifiable, Equatable {
    var id = UUID()
    var kind: String
    var value: Double?
    var unit: String?
}
