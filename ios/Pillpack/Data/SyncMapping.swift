import Foundation
import SwiftData

// Maps local records to and from the server's snake_case rows (see backend migrations).
// Text is clipped to the server's column limits so a long note can never get a row rejected.

private func clip(_ s: String?, _ n: Int) -> JSONValue {
    guard let s, !s.isEmpty else { return .null }
    return .string(String(s.prefix(n)))
}

extension JSONValue {
    static func encoded<T: Encodable>(_ value: T) -> JSONValue {
        guard let data = try? JSONEncoder().encode(value),
              let v = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
        return v
    }

    func decoded<T: Decodable>(as type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

private func baseRow(_ id: UUID, created: Date, updated: Date, deleted: Date?) -> SyncRow {
    ["id": .from(id), "created_at": .from(created), "updated_at": .from(updated), "deleted_at": .from(deleted)]
}

extension Dictionary where Key == String, Value == JSONValue {
    func string(_ k: String) -> String? { self[k]?.stringValue }
    func double(_ k: String) -> Double? { self[k]?.doubleValue }
    func int(_ k: String) -> Int? { self[k]?.intValue }
    func bool(_ k: String) -> Bool? { self[k]?.boolValue }
    func uuid(_ k: String) -> UUID? { self[k]?.uuidValue }
    func date(_ k: String) -> Date? { self[k]?.dateValue }
}

protocol SyncApplicable: SyncRecord {
    func apply(_ row: SyncRow)
    static func make(from row: SyncRow) -> Self?
}

// MARK: - Medication (+ its schedule and reminder rows)

extension Medication: SyncApplicable {
    static var table: SyncTable { .medications }

    func rows() -> [SyncTable: [SyncRow]] {
        var m = baseRow(id, created: createdAt, updated: updatedAt, deleted: deletedAt)
        m["name"] = .string(String(name.prefix(200)))
        m["brand_name"] = clip(brandName, 200)
        m["generic_name"] = clip(genericName, 200)
        m["rxcui"] = clip(rxcui, 20)
        m["ndc"] = clip(ndc, 20)
        m["form"] = .string(formRaw)
        m["category"] = .string(categoryRaw)
        m["strength"] = .from(strength)
        m["strength_unit"] = clip(strengthUnit, 20)
        m["dose_amount"] = .number(max(0.001, doseAmount))
        m["dose_unit"] = .string(String(doseUnit.prefix(20)))
        m["shape"] = .string(shapeRaw)
        m["color_hex"] = .string(colorHex)
        m["secondary_color_hex"] = .from(secondaryColorHex)
        m["imprint"] = clip(imprint, 40)
        m["is_prescription"] = .bool(isPrescription)
        m["is_prn"] = .bool(isPRN)
        m["prescriber"] = clip(prescriber, 120)
        m["pharmacy_name"] = clip(pharmacyName, 120)
        m["pharmacy_phone"] = clip(pharmacyPhone, 40)
        m["rx_number"] = clip(rxNumber, 60)
        m["instructions"] = clip(instructions, 2000)
        m["food_instruction"] = .string(foodRaw)
        m["notes"] = clip(notes, 4000)
        m["start_date"] = .from(startDateString)
        m["end_date"] = .from(endDateString)
        m["inventory_enabled"] = .bool(inventoryEnabled)
        m["low_stock_days"] = .number(Double(max(0, min(365, lowStockDays))))
        m["prescription_expires_on"] = .from(prescriptionExpiresString)
        m["refills_remaining"] = .from(refillsRemaining.map { max(0, min(99, $0)) })
        m["photo_path"] = clip(photoPath, 300)
        m["archived_at"] = .from(archivedAt)

        let s = schedule
        var sched = baseRow(DoseKey.scheduleID(medicationID: id), created: createdAt, updated: updatedAt, deleted: deletedAt)
        sched["medication_id"] = .from(id)
        sched["kind"] = .string(isPRN ? ScheduleKind.asNeeded.rawValue : s.kind.rawValue)
        sched["times"] = .encoded(Array(s.normalizedTimes.prefix(24)))
        sched["weekdays"] = .encoded(s.weekdays.filter { (1...7).contains($0) })
        sched["interval_days"] = .from(s.intervalDays.map { max(1, min(365, $0)) })
        sched["cycle_on_days"] = .from(s.cycleOnDays.map { max(1, min(365, $0)) })
        sched["cycle_off_days"] = .from(s.cycleOffDays.map { max(0, min(365, $0)) })
        sched["anchor_date"] = .from(s.anchorDate)
        sched["alternating_amounts"] = .encoded(s.alternatingAmounts)
        sched["time_zone_mode"] = .string(s.timeZoneMode.rawValue)
        sched["fixed_time_zone"] = clip(s.fixedTimeZone, 64)
        sched["history"] = .encoded(Array(scheduleHistory.suffix(200)))

        let r = reminders
        var rem = baseRow(DoseKey.reminderID(medicationID: id), created: createdAt, updated: updatedAt, deleted: deletedAt)
        rem["medication_id"] = .from(id)
        rem["enabled"] = .bool(r.enabled)
        rem["follow_up_minutes"] = .from(r.followUpMinutes.map { max(5, min(240, $0)) })
        rem["snooze_minutes"] = .number(Double(max(1, min(240, r.snoozeMinutes))))
        rem["refill_reminders"] = .bool(r.refillReminders)

        return [.medications: [m], .medicationSchedules: [sched], .reminderConfigs: [rem]]
    }

    func apply(_ r: SyncRow) {
        name = r.string("name") ?? name
        brandName = r.string("brand_name")
        genericName = r.string("generic_name")
        rxcui = r.string("rxcui")
        ndc = r.string("ndc")
        formRaw = r.string("form") ?? formRaw
        categoryRaw = r.string("category") ?? categoryRaw
        strength = r.double("strength")
        strengthUnit = r.string("strength_unit")
        doseAmount = r.double("dose_amount") ?? doseAmount
        doseUnit = r.string("dose_unit") ?? doseUnit
        shapeRaw = r.string("shape") ?? shapeRaw
        colorHex = r.string("color_hex") ?? colorHex
        secondaryColorHex = r.string("secondary_color_hex")
        imprint = r.string("imprint")
        isPrescription = r.bool("is_prescription") ?? isPrescription
        isPRN = r.bool("is_prn") ?? isPRN
        prescriber = r.string("prescriber")
        pharmacyName = r.string("pharmacy_name")
        pharmacyPhone = r.string("pharmacy_phone")
        rxNumber = r.string("rx_number")
        instructions = r.string("instructions")
        foodRaw = r.string("food_instruction") ?? foodRaw
        notes = r.string("notes")
        startDateString = r.string("start_date")
        endDateString = r.string("end_date")
        inventoryEnabled = r.bool("inventory_enabled") ?? inventoryEnabled
        lowStockDays = r.int("low_stock_days") ?? lowStockDays
        prescriptionExpiresString = r.string("prescription_expires_on")
        refillsRemaining = r.int("refills_remaining")
        photoPath = r.string("photo_path")
        archivedAt = r.date("archived_at")
        createdAt = r.date("created_at") ?? createdAt
        updatedAt = r.date("updated_at") ?? updatedAt
        deletedAt = r.date("deleted_at")
        needsSync = false
    }

    func applySchedule(_ r: SyncRow) {
        var s = DoseSchedule()
        s.kind = ScheduleKind(rawValue: r.string("kind") ?? "") ?? .daily
        s.times = r["times"]?.decoded(as: [DoseTime].self) ?? []
        s.weekdays = r["weekdays"]?.decoded(as: [Int].self) ?? []
        s.intervalDays = r.int("interval_days")
        s.cycleOnDays = r.int("cycle_on_days")
        s.cycleOffDays = r.int("cycle_off_days")
        s.anchorDate = r["anchor_date"]?.localDateValue
        s.alternatingAmounts = r["alternating_amounts"]?.decoded(as: [Double].self) ?? []
        s.timeZoneMode = TimeZoneMode(rawValue: r.string("time_zone_mode") ?? "") ?? .floating
        s.fixedTimeZone = r.string("fixed_time_zone")
        schedule = s
        scheduleHistory = r["history"]?.decoded(as: [ScheduleVersion].self) ?? []
    }

    func applyReminders(_ r: SyncRow) {
        reminders = ReminderSettings(enabled: r.bool("enabled") ?? true, followUpMinutes: r.int("follow_up_minutes"),
                                     snoozeMinutes: r.int("snooze_minutes") ?? 10, refillReminders: r.bool("refill_reminders") ?? true)
    }

    static func make(from r: SyncRow) -> Medication? {
        guard let id = r.id, let name = r.string("name") else { return nil }
        let m = Medication(id: id, name: name)
        m.apply(r)
        return m
    }
}

// MARK: - Doses and inventory

extension DoseEvent: SyncApplicable {
    static var table: SyncTable { .doseEvents }

    func rows() -> [SyncTable: [SyncRow]] {
        var r = baseRow(id, created: createdAt, updated: updatedAt, deleted: deletedAt)
        r["medication_id"] = .from(medicationID)
        r["scheduled_for"] = .from(scheduledFor)
        r["status"] = .string(statusRaw)
        r["amount"] = .from(amount)
        r["taken_at"] = .from(status == .taken ? (takenAt ?? loggedAt) : takenAt)
        r["snoozed_until"] = .from(snoozedUntil)
        r["source"] = .string(sourceRaw)
        r["note"] = clip(note, 1000)
        r["logged_at"] = .from(loggedAt)
        return [.doseEvents: [r]]
    }

    func apply(_ r: SyncRow) {
        medicationID = r.uuid("medication_id") ?? medicationID
        scheduledFor = r.date("scheduled_for")
        statusRaw = r.string("status") ?? statusRaw
        amount = r.double("amount")
        takenAt = r.date("taken_at")
        snoozedUntil = r.date("snoozed_until")
        sourceRaw = r.string("source") ?? sourceRaw
        note = r.string("note")
        loggedAt = r.date("logged_at") ?? loggedAt
        createdAt = r.date("created_at") ?? createdAt
        updatedAt = r.date("updated_at") ?? updatedAt
        deletedAt = r.date("deleted_at")
        needsSync = false
    }

    static func make(from r: SyncRow) -> DoseEvent? {
        guard let id = r.id, let med = r.uuid("medication_id") else { return nil }
        let d = DoseEvent(id: id, medicationID: med, scheduledFor: nil, status: .taken, amount: nil, takenAt: nil, source: .app)
        d.apply(r)
        return d
    }
}

extension InventoryTransaction: SyncApplicable {
    static var table: SyncTable { .inventoryTransactions }

    func rows() -> [SyncTable: [SyncRow]] {
        var r = baseRow(id, created: createdAt, updated: updatedAt, deleted: deletedAt)
        r["medication_id"] = .from(medicationID)
        r["delta"] = .number(delta)
        r["kind"] = .string(kindRaw)
        r["dose_event_id"] = .from(doseEventID)
        r["refill_id"] = .from(refillID)
        r["note"] = clip(note, 500)
        r["occurred_at"] = .from(occurredAt)
        return [.inventoryTransactions: [r]]
    }

    func apply(_ r: SyncRow) {
        medicationID = r.uuid("medication_id") ?? medicationID
        delta = r.double("delta") ?? delta
        kindRaw = r.string("kind") ?? kindRaw
        doseEventID = r.uuid("dose_event_id")
        refillID = r.uuid("refill_id")
        note = r.string("note")
        occurredAt = r.date("occurred_at") ?? occurredAt
        createdAt = r.date("created_at") ?? createdAt
        updatedAt = r.date("updated_at") ?? updatedAt
        deletedAt = r.date("deleted_at")
        needsSync = false
    }

    static func make(from r: SyncRow) -> InventoryTransaction? {
        guard let id = r.id, let med = r.uuid("medication_id") else { return nil }
        let t = InventoryTransaction(id: id, medicationID: med, delta: 0, kind: .adjustment, occurredAt: Date())
        t.apply(r)
        return t
    }
}

extension Refill: SyncApplicable {
    static var table: SyncTable { .refills }

    func rows() -> [SyncTable: [SyncRow]] {
        var r = baseRow(id, created: createdAt, updated: updatedAt, deleted: deletedAt)
        r["medication_id"] = .from(medicationID)
        r["quantity"] = .number(max(0.001, quantity))
        r["filled_on"] = .string(filledOnString)
        r["pharmacy_name"] = clip(pharmacyName, 120)
        r["rx_number"] = clip(rxNumber, 60)
        r["cost"] = .from(cost)
        r["note"] = clip(note, 1000)
        return [.refills: [r]]
    }

    func apply(_ r: SyncRow) {
        medicationID = r.uuid("medication_id") ?? medicationID
        quantity = r.double("quantity") ?? quantity
        filledOnString = r.string("filled_on") ?? filledOnString
        pharmacyName = r.string("pharmacy_name")
        rxNumber = r.string("rx_number")
        cost = r.double("cost")
        note = r.string("note")
        createdAt = r.date("created_at") ?? createdAt
        updatedAt = r.date("updated_at") ?? updatedAt
        deletedAt = r.date("deleted_at")
        needsSync = false
    }

    static func make(from r: SyncRow) -> Refill? {
        guard let id = r.id, let med = r.uuid("medication_id") else { return nil }
        let x = Refill(id: id, medicationID: med, quantity: 1, filledOn: LocalDate(Date(), calendar: .current))
        x.apply(r)
        return x
    }
}

extension MedicationChange: SyncApplicable {
    static var table: SyncTable { .medicationChanges }

    func rows() -> [SyncTable: [SyncRow]] {
        var r = baseRow(id, created: createdAt, updated: updatedAt, deleted: deletedAt)
        r["medication_id"] = .from(medicationID)
        r["summary"] = .string(String(summary.prefix(500)))
        r["changed_at"] = .from(changedAt)
        return [.medicationChanges: [r]]
    }

    func apply(_ r: SyncRow) {
        medicationID = r.uuid("medication_id") ?? medicationID
        summary = r.string("summary") ?? summary
        changedAt = r.date("changed_at") ?? changedAt
        createdAt = r.date("created_at") ?? createdAt
        updatedAt = r.date("updated_at") ?? updatedAt
        deletedAt = r.date("deleted_at")
        needsSync = false
    }

    static func make(from r: SyncRow) -> MedicationChange? {
        guard let id = r.id, let med = r.uuid("medication_id") else { return nil }
        let x = MedicationChange(id: id, medicationID: med, summary: "")
        x.apply(r)
        return x
    }
}

// MARK: - Journal

extension JournalEntry: SyncApplicable {
    static var table: SyncTable { .journalEntries }

    func rows() -> [SyncTable: [SyncRow]] {
        var r = baseRow(id, created: createdAt, updated: updatedAt, deleted: deletedAt)
        r["recorded_at"] = .from(recordedAt)
        func scale(_ v: Int?, _ lo: Int, _ hi: Int) -> JSONValue { .from(v.map { max(lo, min(hi, $0)) }) }
        r["mood"] = scale(mood, 1, 5)
        r["energy"] = scale(energy, 1, 5)
        r["sleep_quality"] = scale(sleepQuality, 1, 5)
        r["stress"] = scale(stress, 1, 5)
        r["appetite"] = scale(appetite, 1, 5)
        r["pain"] = scale(pain, 0, 10)
        r["headache"] = scale(headache, 0, 10)
        r["tags"] = .encoded(Array(tags.prefix(30)).map { String($0.prefix(40)) })
        r["note"] = clip(note, 8000)
        return [.journalEntries: [r]]
    }

    func apply(_ r: SyncRow) {
        recordedAt = r.date("recorded_at") ?? recordedAt
        mood = r.int("mood")
        energy = r.int("energy")
        sleepQuality = r.int("sleep_quality")
        stress = r.int("stress")
        appetite = r.int("appetite")
        pain = r.int("pain")
        headache = r.int("headache")
        tags = r["tags"]?.decoded(as: [String].self) ?? []
        note = r.string("note")
        createdAt = r.date("created_at") ?? createdAt
        updatedAt = r.date("updated_at") ?? updatedAt
        deletedAt = r.date("deleted_at")
        needsSync = false
    }

    static func make(from r: SyncRow) -> JournalEntry? {
        guard let id = r.id else { return nil }
        let x = JournalEntry(id: id)
        x.apply(r)
        return x
    }
}

extension Symptom: SyncApplicable {
    static var table: SyncTable { .symptoms }

    func rows() -> [SyncTable: [SyncRow]] {
        var r = baseRow(id, created: createdAt, updated: updatedAt, deleted: deletedAt)
        r["entry_id"] = .from(entryID)
        r["name"] = .string(String(name.prefix(120)))
        r["severity"] = .number(Double(max(0, min(10, severity))))
        r["suspected_medication_id"] = .from(suspectedMedicationID)
        r["is_side_effect"] = .bool(isSideEffect)
        r["recorded_at"] = .from(recordedAt)
        return [.symptoms: [r]]
    }

    func apply(_ r: SyncRow) {
        entryID = r.uuid("entry_id")
        name = r.string("name") ?? name
        severity = r.int("severity") ?? severity
        suspectedMedicationID = r.uuid("suspected_medication_id")
        isSideEffect = r.bool("is_side_effect") ?? false
        recordedAt = r.date("recorded_at") ?? recordedAt
        createdAt = r.date("created_at") ?? createdAt
        updatedAt = r.date("updated_at") ?? updatedAt
        deletedAt = r.date("deleted_at")
        needsSync = false
    }

    static func make(from r: SyncRow) -> Symptom? {
        guard let id = r.id else { return nil }
        let x = Symptom(id: id, entryID: nil, name: "", severity: 0, recordedAt: Date())
        x.apply(r)
        return x
    }
}

extension HealthObservation: SyncApplicable {
    static var table: SyncTable { .healthObservations }

    func rows() -> [SyncTable: [SyncRow]] {
        var r = baseRow(id, created: createdAt, updated: updatedAt, deleted: deletedAt)
        r["entry_id"] = .from(entryID)
        r["kind"] = .string(String(kind.prefix(60)))
        r["value"] = .number(value)
        r["unit"] = clip(unit, 20)
        r["recorded_at"] = .from(recordedAt)
        r["source"] = .string("manual") // Apple Health data is never uploaded.
        return [.healthObservations: [r]]
    }

    func apply(_ r: SyncRow) {
        entryID = r.uuid("entry_id")
        kind = r.string("kind") ?? kind
        value = r.double("value") ?? value
        unit = r.string("unit")
        recordedAt = r.date("recorded_at") ?? recordedAt
        createdAt = r.date("created_at") ?? createdAt
        updatedAt = r.date("updated_at") ?? updatedAt
        deletedAt = r.date("deleted_at")
        needsSync = false
    }

    static func make(from r: SyncRow) -> HealthObservation? {
        guard let id = r.id else { return nil }
        let x = HealthObservation(id: id, entryID: nil, kind: "", value: 0, unit: nil, recordedAt: Date())
        x.apply(r)
        return x
    }
}

extension GeneratedInsight: SyncApplicable {
    static var table: SyncTable { .generatedInsights }

    func rows() -> [SyncTable: [SyncRow]] {
        var r = baseRow(id, created: createdAt, updated: updatedAt, deleted: deletedAt)
        r["kind"] = .string(kind)
        r["method"] = .string(method)
        r["title"] = .string(String(title.prefix(200)))
        r["body"] = .string(String(body.prefix(8000)))
        r["period_start"] = .from(periodStart)
        r["period_end"] = .from(periodEnd)
        r["sources"] = (try? JSONDecoder().decode(JSONValue.self, from: Data(sourcesJSON.utf8))) ?? .array([])
        return [.generatedInsights: [r]]
    }

    func apply(_ r: SyncRow) {
        kind = r.string("kind") ?? kind
        method = r.string("method") ?? method
        title = r.string("title") ?? title
        body = r.string("body") ?? body
        periodStart = r.date("period_start")
        periodEnd = r.date("period_end")
        if let s = r["sources"], let d = try? JSONEncoder().encode(s) { sourcesJSON = String(decoding: d, as: UTF8.self) }
        createdAt = r.date("created_at") ?? createdAt
        updatedAt = r.date("updated_at") ?? updatedAt
        deletedAt = r.date("deleted_at")
        needsSync = false
    }

    static func make(from r: SyncRow) -> GeneratedInsight? {
        guard let id = r.id else { return nil }
        let x = GeneratedInsight(id: id, kind: "weekly_summary", method: "statistical", title: "", body: "", periodStart: nil, periodEnd: nil)
        x.apply(r)
        return x
    }
}

extension Consent: SyncApplicable {
    static var table: SyncTable { .consents }

    func rows() -> [SyncTable: [SyncRow]] {
        var r = baseRow(id, created: createdAt, updated: updatedAt, deleted: deletedAt)
        r["kind"] = .string(kind)
        r["granted"] = .bool(granted)
        r["policy_version"] = .string(String(policyVersion.prefix(32)))
        r["recorded_at"] = .from(recordedAt)
        return [.consents: [r]]
    }

    func apply(_ r: SyncRow) {
        kind = r.string("kind") ?? kind
        granted = r.bool("granted") ?? granted
        policyVersion = r.string("policy_version") ?? policyVersion
        recordedAt = r.date("recorded_at") ?? recordedAt
        createdAt = r.date("created_at") ?? createdAt
        updatedAt = r.date("updated_at") ?? updatedAt
        deletedAt = r.date("deleted_at")
        needsSync = false
    }

    static func make(from r: SyncRow) -> Consent? {
        guard let id = r.id, let kind = r.string("kind") else { return nil }
        let x = Consent(kind: kind, granted: false, policyVersion: "")
        x.id = id
        x.apply(r)
        return x
    }
}
