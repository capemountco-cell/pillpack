import AppIntents
import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Marks one scheduled dose as taken or skipped. Used by interactive widgets and Shortcuts.
/// In the app process it logs straight into the database; in the widget extension it queues the
/// action for the app and updates the widget immediately.
struct LogDoseIntent: AppIntent {
    static var title: LocalizedStringResource = "Log a Dose"
    static var description = IntentDescription("Marks a scheduled dose as taken or skipped.")
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Dose") var slotID: String
    @Parameter(title: "Medication") var medicationID: String
    @Parameter(title: "Scheduled time") var scheduledAt: Date
    @Parameter(title: "Taken", default: true) var taken: Bool

    init() {}

    init(slotID: UUID, medicationID: UUID, scheduledAt: Date, taken: Bool = true) {
        self.slotID = slotID.uuidString
        self.medicationID = medicationID.uuidString
        self.scheduledAt = scheduledAt
        self.taken = taken
    }

    func perform() async throws -> some IntentResult {
        guard let slot = UUID(uuidString: slotID), let med = UUID(uuidString: medicationID) else { return .result() }
        let action = PendingDoseAction(slotID: slot, medicationID: med, scheduledAt: scheduledAt, action: taken ? "taken" : "skipped", at: Date())
        #if WIDGET_EXTENSION
        PendingDoseAction.enqueue(action)
        var snap = WidgetSnapshot.load()
        snap.mark(slot, status: action.action)
        snap.save()
        WidgetCenter.shared.reloadAllTimelines()
        #else
        await MainActor.run { AppModel.shared.apply(action) }
        #endif
        return .result()
    }
}
