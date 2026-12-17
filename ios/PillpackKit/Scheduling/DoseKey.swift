import Foundation

/// Deterministic identifiers, so the same dose slot gets the same ID on every device and after
/// every reinstall. That makes logging idempotent (logging twice updates one record) and lets the
/// server's unique constraint and last-writer-wins merge do the rest.
public enum DoseKey {
    /// The ID of a scheduled dose: medication + local calendar day + wall-clock time.
    /// Keyed on the wall clock (not the absolute instant) so a "floating" 08:00 dose keeps its
    /// identity after the person travels or the clocks change.
    public static func slotID(medicationID: UUID, day: LocalDate, time: DoseTime) -> UUID {
        stableUUID("dose|\(medicationID.uuidString.lowercased())|\(day)|\(time.label)")
    }

    /// The inventory ledger row created by a taken dose (at most one per dose).
    public static func inventoryID(forDose doseID: UUID) -> UUID {
        stableUUID("inv|\(doseID.uuidString.lowercased())")
    }

    /// The inventory ledger row created by a refill.
    public static func inventoryID(forRefill refillID: UUID) -> UUID {
        stableUUID("refill|\(refillID.uuidString.lowercased())")
    }

    /// Schedule and reminder rows are one-per-medication.
    public static func scheduleID(medicationID: UUID) -> UUID {
        stableUUID("schedule|\(medicationID.uuidString.lowercased())")
    }

    public static func reminderID(medicationID: UUID) -> UUID {
        stableUUID("reminder|\(medicationID.uuidString.lowercased())")
    }

    /// A version-5-style UUID derived from two independent 64-bit FNV-1a hashes of the input.
    public static func stableUUID(_ input: String) -> UUID {
        let bytes = Array(input.utf8)
        let h1 = fnv1a(bytes, seed: 0xcbf29ce484222325)
        let h2 = fnv1a(bytes, seed: 0x84222325cbf29ce4 ^ 0x9e3779b97f4a7c15)
        var b = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            b[i] = UInt8((h1 >> (UInt64(i) * 8)) & 0xff)
            b[8 + i] = UInt8((h2 >> (UInt64(i) * 8)) & 0xff)
        }
        b[6] = (b[6] & 0x0f) | 0x50 // version 5
        b[8] = (b[8] & 0x3f) | 0x80 // RFC 4122 variant
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private static func fnv1a(_ bytes: [UInt8], seed: UInt64) -> UInt64 {
        var hash = seed
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        // Final avalanche (splitmix64) so similar inputs differ in every byte.
        hash ^= hash >> 30; hash = hash &* 0xbf58476d1ce4e5b9
        hash ^= hash >> 27; hash = hash &* 0x94d049bb133111eb
        hash ^= hash >> 31
        return hash
    }
}
