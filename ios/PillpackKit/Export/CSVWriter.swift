import Foundation

/// RFC 4180 CSV with formula-injection protection (cells starting with = + - @ are prefixed
/// with an apostrophe so spreadsheet apps do not execute them).
public struct CSVWriter: Sendable {
    public private(set) var lines: [String] = []

    public init(header: [String]) {
        lines.append(Self.row(header))
    }

    public mutating func append(_ fields: [String?]) {
        lines.append(Self.row(fields.map { $0 ?? "" }))
    }

    public var text: String { lines.joined(separator: "\r\n") + "\r\n" }

    public static func escape(_ raw: String) -> String {
        var s = raw
        if let f = s.first, "=+-@\t\r".contains(f), Double(s) == nil { s = "'" + s }
        if s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    static func row(_ fields: [String]) -> String { fields.map(escape).joined(separator: ",") }
}
