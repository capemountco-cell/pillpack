import Foundation

/// Files shared between the app, the widget extension and intents through the App Group.
/// If the App Group is unavailable (for example some sideloading setups), everything falls back
/// to the app's own container: the app keeps working and widgets show a placeholder.
enum AppGroup {
    static let identifier = "group.com.capemount.pillpack"

    static var containerURL: URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            return url
        }
        let fallback = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    static var isShared: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) != nil
    }

    static func url(_ name: String) -> URL { containerURL.appendingPathComponent(name) }

    static func write<T: Encodable>(_ value: T, to name: String) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        guard let data = try? enc.encode(value) else { return }
        // Readable after first unlock so widgets and notification actions work on a locked phone.
        try? data.write(to: url(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(type, from: data)
    }
}

/// What the widgets show. Written by the app whenever doses change.
struct WidgetSnapshot: Codable, Equatable {
    struct Dose: Codable, Equatable, Identifiable {
        var id: UUID              // slot ID
        var medicationID: UUID
        var name: String
        var detail: String
        var scheduledAt: Date
        var status: String        // "pending", "taken", "skipped"
        var colorHex: String
        var form: String
        var shape: String
    }

    var generatedAt: Date
    var doses: [Dose]
    var lowStockNames: [String]
    var hideNames: Bool

    static let fileName = "widget-snapshot.json"
    static let empty = WidgetSnapshot(generatedAt: Date(timeIntervalSince1970: 0), doses: [], lowStockNames: [], hideNames: false)

    static func load() -> WidgetSnapshot { AppGroup.read(WidgetSnapshot.self, from: fileName) ?? .empty }
    func save() { AppGroup.write(self, to: Self.fileName) }

    func doses(on day: Date, calendar: Calendar = .current) -> [Dose] {
        doses.filter { calendar.isDate($0.scheduledAt, inSameDayAs: day) }.sorted { $0.scheduledAt < $1.scheduledAt }
    }

    func nextPending(after date: Date, calendar: Calendar = .current) -> Dose? {
        let today = doses(on: date, calendar: calendar).filter { $0.status == "pending" }
        // Overdue doses today first, then the next upcoming one.
        return today.first ?? doses.filter { $0.status == "pending" && $0.scheduledAt > date }.min { $0.scheduledAt < $1.scheduledAt }
    }

    /// Marks a dose in the snapshot so the widget updates instantly after a tap.
    mutating func mark(_ slotID: UUID, status: String) {
        if let i = doses.firstIndex(where: { $0.id == slotID }) { doses[i].status = status }
    }
}

/// Actions taken outside the app process (widget buttons), applied by the app on next launch
/// or foreground. Each has the dose's deterministic slot ID, so applying twice is harmless.
struct PendingDoseAction: Codable, Equatable {
    var slotID: UUID
    var medicationID: UUID
    var scheduledAt: Date
    var action: String           // "taken" or "skipped"
    var at: Date

    static let fileName = "pending-actions.json"

    static func enqueue(_ a: PendingDoseAction) {
        var all = AppGroup.read([PendingDoseAction].self, from: fileName) ?? []
        all.removeAll { $0.slotID == a.slotID }
        all.append(a)
        AppGroup.write(all, to: fileName)
    }

    static func drain() -> [PendingDoseAction] {
        let all = AppGroup.read([PendingDoseAction].self, from: fileName) ?? []
        if !all.isEmpty { AppGroup.write([PendingDoseAction](), to: fileName) }
        return all
    }
}
