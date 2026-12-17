import Foundation

/// A JSON value, used for sync rows so every table can share one code path.
public enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value") }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n == n.rounded(), abs(n) < 1e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    public var isNull: Bool { self == .null }

    /// Numbers may arrive as JSON numbers or, for Postgres numeric, as strings.
    public var doubleValue: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s)
        default: return nil
        }
    }

    public var intValue: Int? { doubleValue.map { Int($0) } }
    public var uuidValue: UUID? { stringValue.flatMap(UUID.init(uuidString:)) }
    public var dateValue: Date? { stringValue.flatMap(PostgresDate.parse) }
    public var localDateValue: LocalDate? { stringValue.flatMap(LocalDate.init(string:)) }

    // Convenience constructors that map Swift optionals to JSON null.
    public static func from(_ s: String?) -> JSONValue { s.map(JSONValue.string) ?? .null }
    public static func from(_ d: Double?) -> JSONValue { d.map(JSONValue.number) ?? .null }
    public static func from(_ i: Int?) -> JSONValue { i.map { .number(Double($0)) } ?? .null }
    public static func from(_ b: Bool?) -> JSONValue { b.map(JSONValue.bool) ?? .null }
    public static func from(_ u: UUID?) -> JSONValue { u.map { .string($0.uuidString.lowercased()) } ?? .null }
    public static func from(_ d: Date?) -> JSONValue { d.map { .string(PostgresDate.format($0)) } ?? .null }
    public static func from(_ d: LocalDate?) -> JSONValue { d.map { .string($0.description) } ?? .null }
}

public typealias SyncRow = [String: JSONValue]

public extension Dictionary where Key == String, Value == JSONValue {
    var id: UUID? { self["id"]?.uuidValue }
    var updatedAt: Date? { self["updated_at"]?.dateValue }
    var deletedAt: Date? { self["deleted_at"]?.dateValue }
}

/// Timestamps as Postgres writes them ("2026-12-17 08:00:00.123456+00", ISO-8601 with or without
/// fraction, offsets like +05:30 or Z), and as the app sends them (ISO-8601 UTC, milliseconds).
public enum PostgresDate {
    public static func parse(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let chars = Array(s.utf8)
        guard chars.count >= 19 else { return nil }
        func num(_ from: Int, _ len: Int) -> Int? {
            guard from + len <= chars.count else { return nil }
            var v = 0
            for i in from..<(from + len) {
                let c = chars[i]
                guard c >= 48 && c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            return v
        }
        guard let y = num(0, 4), chars[4] == 45, let mo = num(5, 2), chars[7] == 45, let d = num(8, 2),
              chars[10] == 84 || chars[10] == 32 || chars[10] == 116,
              let h = num(11, 2), chars[13] == 58, let mi = num(14, 2), chars[16] == 58, let se = num(17, 2)
        else { return nil }
        var i = 19
        var fraction = 0.0
        if i < chars.count && chars[i] == 46 {
            i += 1
            var scale = 0.1
            while i < chars.count, chars[i] >= 48, chars[i] <= 57 {
                fraction += Double(chars[i] - 48) * scale
                scale /= 10
                i += 1
            }
        }
        var offset = 0
        if i < chars.count {
            let c = chars[i]
            if c == 90 || c == 122 { offset = 0 }
            else if c == 43 || c == 45 {
                let sign = c == 43 ? 1 : -1
                guard let oh = num(i + 1, 2) else { return nil }
                var om = 0
                var j = i + 3
                if j < chars.count && chars[j] == 58 { j += 1 }
                if let m = num(j, 2) { om = m }
                offset = sign * (oh * 3600 + om * 60)
            } else { return nil }
        }
        let days = LocalDate(year: y, month: mo, day: d).dayNumber - LocalDate(year: 1970, month: 1, day: 1).dayNumber
        let seconds = Double(days * 86_400 + h * 3600 + mi * 60 + se - offset) + fraction
        return Date(timeIntervalSince1970: seconds)
    }

    /// ISO-8601 UTC with millisecond precision ("2026-12-17T08:00:00.123Z").
    public static func format(_ date: Date) -> String {
        let total = date.timeIntervalSince1970
        var secs = Int(total.rounded(.down))
        var ms = Int(((total - Double(secs)) * 1000).rounded())
        if ms == 1000 { secs += 1; ms = 0 }
        let days = Int((Double(secs) / 86_400).rounded(.down))
        let rem = secs - days * 86_400
        let ld = LocalDate(dayNumber: LocalDate(year: 1970, month: 1, day: 1).dayNumber + days)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", ld.year, ld.month, ld.day, rem / 3600, (rem % 3600) / 60, rem % 60, ms)
    }
}
