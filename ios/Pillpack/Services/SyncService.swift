import Foundation
import Network
import Observation
import SwiftData

/// Offline-first sync. The device is the source of truth for the person using it; the cloud copy
/// lets them restore and use more than one device.
///
/// - Push: every record with `needsSync` goes up in parent-first batches. The server upserts by
///   client UUID with last-writer-wins on `updated_at`, so replays and retries are harmless.
/// - Pull: rows changed since our cursor (a server sequence number) come down and are merged:
///   a local edit that has not been pushed yet and is newer wins; otherwise the server copy wins.
/// - Triggers: launch, foreground, a few seconds after any edit, and when connectivity returns.
@MainActor
@Observable
final class SyncService {
    enum State: Equatable {
        case disabled
        case idle(lastSync: Date?)
        case syncing
        case offline
        case failed(String)
    }

    private(set) var state: State = .disabled
    private(set) var isOnline = true
    private(set) var pendingCount = 0
    private(set) var lastRejections: [PushResponse.Rejection] = []

    @ObservationIgnored private let client: SupabaseClient
    @ObservationIgnored private let repo: Repository
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored var onRemoteChanges: (() -> Void)?
    @ObservationIgnored var isEnabled: () -> Bool = { false }

    init(client: SupabaseClient, repo: Repository) {
        self.client = client
        self.repo = repo
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                let cameBack = online && !self.isOnline
                self.isOnline = online
                if !online, self.state != .disabled { self.state = .offline }
                if cameBack { self.syncSoon(delay: 1) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "pillpack.network"))
    }

    private var cursorKey: String { "sync.cursor.\(client.auth?.userID ?? "none")" }
    private var lastSyncKey: String { "sync.last.\(client.auth?.userID ?? "none")" }

    var lastSync: Date? { UserDefaults.standard.object(forKey: lastSyncKey) as? Date }

    func refreshState() {
        pendingCount = dirtyCount()
        if !isEnabled() || !client.isSignedIn { state = .disabled }
        else if !isOnline { state = .offline }
        else if state == .disabled || state == .offline { state = .idle(lastSync: lastSync) }
    }

    /// Debounced sync after local edits.
    func syncSoon(delay: TimeInterval = 4) {
        pendingCount = dirtyCount()
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    func syncNow() async {
        refreshState()
        guard isEnabled(), client.isSignedIn, isOnline, !running else { return }
        running = true
        state = .syncing
        defer { running = false }
        do {
            try await ensureProfile()
            try await push()
            let changed = try await pull()
            UserDefaults.standard.set(Date(), forKey: lastSyncKey)
            state = .idle(lastSync: Date())
            if changed { onRemoteChanges?() }
        } catch APIError.offline {
            state = .offline
        } catch APIError.notSignedIn {
            state = .failed("Your session ended. Sign in again to keep syncing.")
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? "Sync didn't finish. It will try again.")
        }
        pendingCount = dirtyCount()
    }

    /// Forget the cursor so the next sync pulls everything (used after sign-in on a new device).
    func resetCursor() { UserDefaults.standard.removeObject(forKey: cursorKey) }

    // MARK: Push

    private func ensureProfile() async throws {
        let key = "sync.profile.\(client.auth?.userID ?? "")"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let _: SupabaseClient.EmptyResponse = try await client.rpc("pillpack_ensure_profile",
                                                                   ["p_display_name": nil, "p_time_zone": TimeZone.current.identifier] as [String: String?])
        UserDefaults.standard.set(true, forKey: key)
    }

    private func dirtyRecords() -> [any SyncApplicable] {
        var out: [any SyncApplicable] = []
        func add<T: SyncApplicable>(_ type: T.Type) {
            for r in repo.all(type) where r.needsSync { out.append(r) }
        }
        add(Medication.self)
        add(Consent.self)
        add(DoseEvent.self)
        add(Refill.self)
        add(InventoryTransaction.self)
        add(MedicationChange.self)
        add(JournalEntry.self)
        add(Symptom.self)
        add(HealthObservation.self)
        add(GeneratedInsight.self)
        return out
    }

    func dirtyCount() -> Int { dirtyRecords().count }

    private func push() async throws {
        let dirty = dirtyRecords()
        guard !dirty.isEmpty else { return }
        // Remember the edit time we are sending, so an edit made during the upload stays dirty.
        let sentAt = Dictionary(dirty.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: { a, _ in a })
        var changes: [SyncTable: [SyncRow]] = [:]
        for r in dirty { for (t, rows) in r.rows() { changes[t, default: []] += rows } }

        var rejected: [PushResponse.Rejection] = []
        for batch in SyncMerge.batches(changes, maxRows: 500) {
            let resp: PushResponse = try await client.rpc("pillpack_sync_push", PushRequest(changes: batch))
            rejected += resp.rejected
        }
        lastRejections = rejected
        let rejectedIDs = Set(rejected.compactMap { $0.id.flatMap(UUID.init(uuidString:)) })
        for r in dirty where !rejectedIDs.contains(r.id) && sentAt[r.id] == r.updatedAt {
            r.needsSync = false
        }
        // Rejected rows stay queued; a rejection is a bug or a constraint the UI should have caught,
        // so it is surfaced in Profile > Sync rather than retried forever in silence.
        repo.save()
    }

    // MARK: Pull

    private func pull() async throws -> Bool {
        var cursor = Int64(UserDefaults.standard.integer(forKey: cursorKey))
        var changed = false
        var orphanSchedules: [UUID: SyncRow] = [:]
        var orphanReminders: [UUID: SyncRow] = [:]
        for _ in 0..<50 {
            let page: PullResponse = try await client.rpc("pillpack_sync_pull", PullArgs(since: cursor, max_rows: 1000))
            for (table, rows) in page.orderedTables {
                for row in rows { if merge(table: table, row: row, orphanSchedules: &orphanSchedules, orphanReminders: &orphanReminders) { changed = true } }
            }
            repo.save()
            cursor = page.cursor
            UserDefaults.standard.set(Int(cursor), forKey: cursorKey)
            if !page.hasMore { break }
        }
        return changed
    }

    private struct PullArgs: Encodable {
        let since: Int64
        let max_rows: Int
    }

    /// Applies one server row. Returns true if local data changed.
    private func merge(table: SyncTable, row: SyncRow, orphanSchedules: inout [UUID: SyncRow], orphanReminders: inout [UUID: SyncRow]) -> Bool {
        switch table {
        case .medications:
            let applied: Bool = upsert(Medication.self, row)
            if let id = row.id, let med = repo.medication(id) {
                if let s = orphanSchedules.removeValue(forKey: id) { med.applySchedule(s) }
                if let r = orphanReminders.removeValue(forKey: id) { med.applyReminders(r) }
            }
            return applied
        case .medicationSchedules, .reminderConfigs:
            guard let medID = row.uuid("medication_id"), row.deletedAt == nil else { return false }
            guard let med = repo.medication(medID) else {
                if table == .medicationSchedules { orphanSchedules[medID] = row } else { orphanReminders[medID] = row }
                return false
            }
            guard SyncMerge.decide(localUpdatedAt: med.updatedAt, localDirty: med.needsSync, remoteUpdatedAt: row.updatedAt) == .applyRemote else { return false }
            if table == .medicationSchedules { med.applySchedule(row) } else { med.applyReminders(row) }
            return true
        case .doseEvents: return upsert(DoseEvent.self, row)
        case .refills: return upsert(Refill.self, row)
        case .inventoryTransactions: return upsert(InventoryTransaction.self, row)
        case .medicationChanges: return upsert(MedicationChange.self, row)
        case .journalEntries: return upsert(JournalEntry.self, row)
        case .symptoms: return upsert(Symptom.self, row)
        case .healthObservations: return upsert(HealthObservation.self, row)
        case .generatedInsights: return upsert(GeneratedInsight.self, row)
        case .consents: return upsert(Consent.self, row)
        case .profiles, .userPreferences: return false
        }
    }

    private func upsert<T: SyncApplicable>(_ type: T.Type, _ row: SyncRow) -> Bool {
        guard let id = row.id else { return false }
        if let local = repo.all(T.self).first(where: { $0.id == id }) {
            guard SyncMerge.decide(localUpdatedAt: local.updatedAt, localDirty: local.needsSync, remoteUpdatedAt: row.updatedAt) == .applyRemote else { return false }
            if !local.needsSync, let r = row.updatedAt, abs(r.timeIntervalSince(local.updatedAt)) < 0.001, (row.deletedAt == nil) == (local.deletedAt == nil) {
                return false // our own echo
            }
            local.apply(row)
            return true
        }
        if row.deletedAt != nil { return false } // never seen, already deleted
        guard let fresh = T.make(from: row) else { return false }
        repo.context.insert(fresh)
        return true
    }
}
