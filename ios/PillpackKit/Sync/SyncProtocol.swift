import Foundation

/// The synced tables, parents first so one push satisfies foreign keys.
public enum SyncTable: String, CaseIterable, Codable, Sendable {
    case profiles
    case userPreferences = "user_preferences"
    case consents
    case medications
    case medicationSchedules = "medication_schedules"
    case reminderConfigs = "reminder_configs"
    case doseEvents = "dose_events"
    case refills
    case inventoryTransactions = "inventory_transactions"
    case medicationChanges = "medication_changes"
    case journalEntries = "journal_entries"
    case symptoms
    case healthObservations = "health_observations"
    case generatedInsights = "generated_insights"

    /// Push order (same as the server's pillpack.sync_tables()).
    public var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

public struct PushRequest: Encodable, Sendable {
    public var changes: [String: [SyncRow]]

    public init(changes: [SyncTable: [SyncRow]]) {
        var out: [String: [SyncRow]] = [:]
        for (t, rows) in changes where !rows.isEmpty { out[t.rawValue] = rows }
        self.changes = out
    }
}

public struct PushResponse: Decodable, Sendable, Equatable {
    public struct Rejection: Decodable, Sendable, Equatable {
        public var table: String
        public var id: String?
        public var reason: String
    }

    public var applied: Int
    public var stale: Int
    public var rejected: [Rejection]
}

public struct PullResponse: Decodable, Sendable {
    public var tables: [String: [SyncRow]]
    public var cursor: Int64
    public var hasMore: Bool

    enum CodingKeys: String, CodingKey {
        case tables, cursor
        case hasMore = "has_more"
    }

    public init(tables: [String: [SyncRow]], cursor: Int64, hasMore: Bool) {
        self.tables = tables
        self.cursor = cursor
        self.hasMore = hasMore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tables = (try? c.decode([String: [SyncRow]].self, forKey: .tables)) ?? [:]
        if let i = try? c.decode(Int64.self, forKey: .cursor) { cursor = i }
        else if let s = try? c.decode(String.self, forKey: .cursor), let i = Int64(s) { cursor = i }
        else { cursor = 0 }
        hasMore = (try? c.decode(Bool.self, forKey: .hasMore)) ?? false
    }

    /// Rows grouped by known table, in parent-first order. Unknown tables are ignored.
    public var orderedTables: [(SyncTable, [SyncRow])] {
        tables.compactMap { k, v in SyncTable(rawValue: k).map { ($0, v) } }.sorted { $0.0.order < $1.0.order }
    }
}

public enum MergeDecision: Equatable, Sendable {
    /// Take the server's copy.
    case applyRemote
    /// Keep the local copy (it is newer and will be pushed).
    case keepLocal
}

public enum SyncMerge {
    /// Last writer wins on the edit time stamped by the device that made the edit.
    /// A local edit that has not been pushed yet beats an older server copy; an equal
    /// time keeps the server's copy so every device converges on the same row.
    public static func decide(localUpdatedAt: Date?, localDirty: Bool, remoteUpdatedAt: Date?) -> MergeDecision {
        guard let local = localUpdatedAt else { return .applyRemote }
        guard let remote = remoteUpdatedAt else { return .keepLocal }
        return localDirty && local > remote ? .keepLocal : .applyRemote
    }

    /// Splits a batch so no push exceeds the server's 2,000-row limit, keeping parent tables first.
    public static func batches(_ changes: [SyncTable: [SyncRow]], maxRows: Int = 500) -> [[SyncTable: [SyncRow]]] {
        var out: [[SyncTable: [SyncRow]]] = []
        var current: [SyncTable: [SyncRow]] = [:]
        var count = 0
        for table in SyncTable.allCases {
            guard let rows = changes[table] else { continue }
            var start = 0
            while start < rows.count {
                let room = maxRows - count
                let end = min(rows.count, start + room)
                current[table, default: []].append(contentsOf: rows[start..<end])
                count += end - start
                start = end
                if count >= maxRows {
                    out.append(current)
                    current = [:]
                    count = 0
                }
            }
        }
        if count > 0 { out.append(current) }
        return out
    }
}
