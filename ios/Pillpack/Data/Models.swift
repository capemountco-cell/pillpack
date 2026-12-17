import Foundation
import SwiftData

// Local, offline-first records. Every record carries sync metadata: a client-generated UUID, the
// time of its last edit (`updatedAt`, used for last-writer-wins), a tombstone (`deletedAt`) and
// a `needsSync` flag for the outbox. Nothing is ever hard-deleted until the server has the tombstone.

protocol SyncRecord: PersistentModel {
    var id: UUID { get }
    var updatedAt: Date { get set }
    var deletedAt: Date? { get set }
    var needsSync: Bool { get set }
    static var table: SyncTable { get }
    func rows() -> [SyncTable: [SyncRow]]
}

extension SyncRecord {
    /// Records an edit: bumps the edit time and queues the record for upload.
    func touch(_ now: Date = Date()) {
        updatedAt = max(now, updatedAt.addingTimeInterval(0.001))
        needsSync = true
    }

    var isTombstoned: Bool { deletedAt != nil }
}

@Model
final class Medication {
    @Attribute(.unique) var id: UUID
    var name: String
    var brandName: String?
    var genericName: String?
    var rxcui: String?
    var ndc: String?
    var formRaw: String
    var categoryRaw: String
    var strength: Double?
    var strengthUnit: String?
    var doseAmount: Double
    var doseUnit: String
    var shapeRaw: String
    var colorHex: String
    var secondaryColorHex: String?
    var imprint: String?
    var isPrescription: Bool
    var isPRN: Bool
    var prescriber: String?
    var pharmacyName: String?
    var pharmacyPhone: String?
    var rxNumber: String?
    var instructions: String?
    var foodRaw: String
    var notes: String?
    var startDateString: String?
    var endDateString: String?
    var inventoryEnabled: Bool
    var lowStockDays: Int
    var prescriptionExpiresString: String?
    var refillsRemaining: Int?
    var photoPath: String?
    var archivedAt: Date?
    var scheduleData: Data
    var scheduleHistoryData: Data
    var remindersData: Data
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool

    init(id: UUID = UUID(), name: String, form: MedicationForm = .tablet, doseAmount: Double = 1, doseUnit: String = "tablet",
         schedule: DoseSchedule = DoseSchedule(), reminders: ReminderSettings = ReminderSettings(), now: Date = Date()) {
        self.id = id
        self.name = name
        self.formRaw = form.rawValue
        self.categoryRaw = MedicationCategory.medication.rawValue
        self.doseAmount = doseAmount
        self.doseUnit = doseUnit
        self.shapeRaw = PillShape.round.rawValue
        self.colorHex = "#F4A7B9"
        self.isPrescription = true
        self.isPRN = false
        self.foodRaw = FoodInstruction.none.rawValue
        self.inventoryEnabled = false
        self.lowStockDays = 7
        self.scheduleData = (try? JSONEncoder().encode(schedule)) ?? Data()
        self.scheduleHistoryData = (try? JSONEncoder().encode([ScheduleVersion]())) ?? Data()
        self.remindersData = (try? JSONEncoder().encode(reminders)) ?? Data()
        self.createdAt = now
        self.updatedAt = now
        self.needsSync = true
    }

    var form: MedicationForm {
        get { MedicationForm(rawValue: formRaw) ?? .other }
        set { formRaw = newValue.rawValue }
    }
    var category: MedicationCategory {
        get { MedicationCategory(rawValue: categoryRaw) ?? .medication }
        set { categoryRaw = newValue.rawValue }
    }
    var shape: PillShape {
        get { PillShape(rawValue: shapeRaw) ?? .round }
        set { shapeRaw = newValue.rawValue }
    }
    var food: FoodInstruction {
        get { FoodInstruction(rawValue: foodRaw) ?? .none }
        set { foodRaw = newValue.rawValue }
    }
    var schedule: DoseSchedule {
        get { (try? JSONDecoder().decode(DoseSchedule.self, from: scheduleData)) ?? DoseSchedule() }
        set { scheduleData = (try? JSONEncoder().encode(newValue)) ?? scheduleData }
    }
    var scheduleHistory: [ScheduleVersion] {
        get { (try? JSONDecoder().decode([ScheduleVersion].self, from: scheduleHistoryData)) ?? [] }
        set { scheduleHistoryData = (try? JSONEncoder().encode(newValue)) ?? scheduleHistoryData }
    }
    var reminders: ReminderSettings {
        get { (try? JSONDecoder().decode(ReminderSettings.self, from: remindersData)) ?? ReminderSettings() }
        set { remindersData = (try? JSONEncoder().encode(newValue)) ?? remindersData }
    }
    var startDate: LocalDate? {
        get { startDateString.flatMap(LocalDate.init(string:)) }
        set { startDateString = newValue?.description }
    }
    var endDate: LocalDate? {
        get { endDateString.flatMap(LocalDate.init(string:)) }
        set { endDateString = newValue?.description }
    }
    var prescriptionExpires: LocalDate? {
        get { prescriptionExpiresString.flatMap(LocalDate.init(string:)) }
        set { prescriptionExpiresString = newValue?.description }
    }
    var isArchived: Bool { archivedAt != nil }

    var strengthText: String {
        guard let strength else { return "" }
        return "\(strength.cleanString) \(strengthUnit ?? "mg")".trimmingCharacters(in: .whitespaces)
    }

    var doseText: String {
        let unit = doseAmount == 1 ? doseUnit : NotificationPlanner.unit(doseUnit, doseAmount)
        return "\(doseAmount.cleanString) \(unit)"
    }

    var spec: MedicationSpec {
        MedicationSpec(id: id, name: name, strengthText: strengthText, doseAmount: doseAmount, doseUnit: doseUnit, form: form,
                       isPRN: isPRN, startDate: startDate, endDate: endDate, isArchived: isArchived || deletedAt != nil,
                       schedule: isPRN ? .asNeeded : schedule, reminders: reminders, inventoryEnabled: inventoryEnabled,
                       lowStockDays: lowStockDays, foodInstruction: food, colorHex: colorHex, scheduleHistory: scheduleHistory)
    }
}

@Model
final class DoseEvent {
    @Attribute(.unique) var id: UUID
    var medicationID: UUID
    var scheduledFor: Date?
    var statusRaw: String
    var amount: Double?
    var takenAt: Date?
    var snoozedUntil: Date?
    var sourceRaw: String
    var note: String?
    var loggedAt: Date
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool

    init(id: UUID, medicationID: UUID, scheduledFor: Date?, status: DoseStatus, amount: Double?, takenAt: Date?,
         source: DoseSource, now: Date = Date()) {
        self.id = id
        self.medicationID = medicationID
        self.scheduledFor = scheduledFor
        self.statusRaw = status.rawValue
        self.amount = amount
        self.takenAt = takenAt
        self.sourceRaw = source.rawValue
        self.loggedAt = now
        self.createdAt = now
        self.updatedAt = now
        self.needsSync = true
    }

    var status: DoseStatus {
        get { DoseStatus(rawValue: statusRaw) ?? .taken }
        set { statusRaw = newValue.rawValue }
    }

    var record: DoseRecord {
        DoseRecord(id: id, medicationID: medicationID, scheduledFor: scheduledFor, status: status, takenAt: takenAt,
                   amount: amount, snoozedUntil: snoozedUntil, loggedAt: loggedAt, isDeleted: deletedAt != nil)
    }
}

@Model
final class InventoryTransaction {
    @Attribute(.unique) var id: UUID
    var medicationID: UUID
    var delta: Double
    var kindRaw: String
    var doseEventID: UUID?
    var refillID: UUID?
    var note: String?
    var occurredAt: Date
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool

    init(id: UUID = UUID(), medicationID: UUID, delta: Double, kind: InventoryEntry.Kind, occurredAt: Date, now: Date = Date()) {
        self.id = id
        self.medicationID = medicationID
        self.delta = delta
        self.kindRaw = kind.rawValue
        self.occurredAt = occurredAt
        self.createdAt = now
        self.updatedAt = now
        self.needsSync = true
    }

    var kind: InventoryEntry.Kind { InventoryEntry.Kind(rawValue: kindRaw) ?? .adjustment }

    var entry: InventoryEntry {
        InventoryEntry(id: id, medicationID: medicationID, delta: delta, kind: kind, occurredAt: occurredAt, isDeleted: deletedAt != nil)
    }
}

@Model
final class Refill {
    @Attribute(.unique) var id: UUID
    var medicationID: UUID
    var quantity: Double
    var filledOnString: String
    var pharmacyName: String?
    var rxNumber: String?
    var cost: Double?
    var note: String?
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool

    init(id: UUID = UUID(), medicationID: UUID, quantity: Double, filledOn: LocalDate, now: Date = Date()) {
        self.id = id
        self.medicationID = medicationID
        self.quantity = quantity
        self.filledOnString = filledOn.description
        self.createdAt = now
        self.updatedAt = now
        self.needsSync = true
    }

    var filledOn: LocalDate { LocalDate(string: filledOnString) ?? LocalDate(Date(), calendar: .current) }
}

@Model
final class MedicationChange {
    @Attribute(.unique) var id: UUID
    var medicationID: UUID
    var summary: String
    var changedAt: Date
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool

    init(id: UUID = UUID(), medicationID: UUID, summary: String, changedAt: Date = Date()) {
        self.id = id
        self.medicationID = medicationID
        self.summary = String(summary.prefix(500))
        self.changedAt = changedAt
        self.createdAt = changedAt
        self.updatedAt = changedAt
        self.needsSync = true
    }
}

@Model
final class JournalEntry {
    @Attribute(.unique) var id: UUID
    var recordedAt: Date
    var mood: Int?
    var energy: Int?
    var sleepQuality: Int?
    var stress: Int?
    var appetite: Int?
    var pain: Int?
    var headache: Int?
    var tags: [String]
    var note: String?
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool

    init(id: UUID = UUID(), recordedAt: Date = Date()) {
        self.id = id
        self.recordedAt = recordedAt
        self.tags = []
        self.createdAt = recordedAt
        self.updatedAt = Date()
        self.needsSync = true
    }
}

@Model
final class Symptom {
    @Attribute(.unique) var id: UUID
    var entryID: UUID?
    var name: String
    var severity: Int
    var suspectedMedicationID: UUID?
    var isSideEffect: Bool
    var recordedAt: Date
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool

    init(id: UUID = UUID(), entryID: UUID?, name: String, severity: Int, recordedAt: Date) {
        self.id = id
        self.entryID = entryID
        self.name = name
        self.severity = max(0, min(10, severity))
        self.isSideEffect = false
        self.recordedAt = recordedAt
        self.createdAt = recordedAt
        self.updatedAt = Date()
        self.needsSync = true
    }
}

/// Values the person typed in (blood pressure, weight, glucose...). Apple Health samples are
/// never stored here: they are read live and stay on the device.
@Model
final class HealthObservation {
    @Attribute(.unique) var id: UUID
    var entryID: UUID?
    var kind: String
    var value: Double
    var unit: String?
    var recordedAt: Date
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool

    init(id: UUID = UUID(), entryID: UUID?, kind: String, value: Double, unit: String?, recordedAt: Date) {
        self.id = id
        self.entryID = entryID
        self.kind = kind
        self.value = value
        self.unit = unit
        self.recordedAt = recordedAt
        self.createdAt = recordedAt
        self.updatedAt = Date()
        self.needsSync = true
    }
}

@Model
final class GeneratedInsight {
    @Attribute(.unique) var id: UUID
    var kind: String
    var method: String
    var title: String
    var body: String
    var periodStart: Date?
    var periodEnd: Date?
    var sourcesJSON: String
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool

    init(id: UUID = UUID(), kind: String, method: String, title: String, body: String, periodStart: Date?, periodEnd: Date?, sourcesJSON: String = "[]") {
        self.id = id
        self.kind = kind
        self.method = method
        self.title = String(title.prefix(200))
        self.body = String(body.prefix(8000))
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.sourcesJSON = sourcesJSON
        self.createdAt = Date()
        self.updatedAt = Date()
        self.needsSync = true
    }
}

@Model
final class Consent {
    @Attribute(.unique) var id: UUID
    var kind: String
    var granted: Bool
    var policyVersion: String
    var recordedAt: Date
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    var needsSync: Bool

    init(kind: String, granted: Bool, policyVersion: String, now: Date = Date()) {
        self.id = UUID()
        self.kind = kind
        self.granted = granted
        self.policyVersion = policyVersion
        self.recordedAt = now
        self.createdAt = now
        self.updatedAt = now
        self.needsSync = true
    }
}

enum PillpackSchema {
    static let models: [any PersistentModel.Type] = [
        Medication.self, DoseEvent.self, InventoryTransaction.self, Refill.self, MedicationChange.self,
        JournalEntry.self, Symptom.self, HealthObservation.self, GeneratedInsight.self, Consent.self,
    ]
}
