import Foundation

/// Parses free text from a pharmacy label (OCR) into likely fields. Heuristic: the person always
/// reviews and confirms every field before anything is saved.
public enum LabelTextParser {
    public struct Result: Equatable, Sendable {
        public var name: String?
        public var strength: Double?
        public var strengthUnit: String?
        public var doseAmount: Double?
        public var timesPerDay: Int?
        public var rxNumber: String?
        public var quantity: Double?
        public var refills: Int?
        public var prescriber: String?
        public init() {}
    }

    public static func parse(_ text: String) -> Result {
        var r = Result()
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let upper = text.uppercased()

        if let m = firstMatch(#"(\d+(?:\.\d+)?)\s*(MG|MCG|G|ML|UNITS?|%)\b"#, in: upper) {
            r.strength = Double(m[1])
            r.strengthUnit = m[2].lowercased() == "units" ? "unit" : m[2].lowercased()
        }
        // Drug name: the words right before the strength on the same line.
        if let line = lines.first(where: { firstMatch(#"\d+(?:\.\d+)?\s*(MG|MCG|G|ML|UNITS?)\b"#, in: $0.uppercased()) != nil }),
           let m = firstMatch(#"^([A-Za-z][A-Za-z\- ]{2,40}?)\s+\d"#, in: line) {
            r.name = m[1].trimmingCharacters(in: .whitespaces).capitalized
        }
        let words = ["ONE": 1.0, "TWO": 2, "THREE": 3, "HALF": 0.5, "1": 1, "2": 2, "3": 3, "1/2": 0.5]
        if let m = firstMatch(#"TAKE\s+(ONE|TWO|THREE|HALF|1/2|\d)\s"#, in: upper) { r.doseAmount = words[m[1]] }
        if upper.contains("TWICE") || upper.contains("2 TIMES") || upper.contains("BID") { r.timesPerDay = 2 }
        else if upper.contains("THREE TIMES") || upper.contains("3 TIMES") || upper.contains("TID") { r.timesPerDay = 3 }
        else if upper.contains("FOUR TIMES") || upper.contains("4 TIMES") || upper.contains("QID") { r.timesPerDay = 4 }
        else if upper.contains("ONCE") || upper.contains("DAILY") || upper.contains("EVERY DAY") { r.timesPerDay = 1 }
        if let m = firstMatch(#"RX\s*#?:?\s*([0-9]{5,12})"#, in: upper) { r.rxNumber = m[1] }
        if let m = firstMatch(#"(?:QTY|QUANTITY)\s*:?\s*(\d+)"#, in: upper) { r.quantity = Double(m[1]) }
        if let m = firstMatch(#"(\d+|NO)\s+REFILLS?"#, in: upper) { r.refills = m[1] == "NO" ? 0 : Int(m[1]) }
        else if let m = firstMatch(#"REFILLS?\s*:?\s*(\d+)"#, in: upper) { r.refills = Int(m[1]) }
        if let m = firstMatch(#"(?:DR\.?|PRESCRIBER:?)\s+([A-Z][A-Z\.\- ]{2,40})"#, in: upper) {
            r.prescriber = m[1].trimmingCharacters(in: .whitespaces).capitalized
        }
        return r
    }

    public static func firstMatch(_ pattern: String, in s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
        }
    }
}
