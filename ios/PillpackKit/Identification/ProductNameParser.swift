import Foundation

/// Reads strength, unit, form and display names out of RxNorm / FDA product names such as
/// "sertraline 50 MG Oral Tablet [Zoloft]" or "amoxicillin 250 MG/5ML Oral Suspension".
public enum ProductNameParser {
    public struct Parsed: Equatable, Sendable {
        public var ingredient: String?
        public var brand: String?
        public var strength: Double?
        public var unit: String?
        public var form: MedicationForm?

        /// Brand name when present, otherwise the capitalised ingredient.
        public var displayName: String? { brand ?? ingredient.map { $0.capitalized } }
    }

    public static func parse(_ raw: String) -> Parsed {
        var p = Parsed()
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Packs: "{28 (norethindrone 0.35 MG Oral Tablet) } Pack [Camila]"
        if let open = name.firstIndex(of: "("), let close = name.lastIndex(of: ")"), name.hasPrefix("{"), open < close {
            let inner = String(name[name.index(after: open)..<close])
            let rest = String(name[name.index(after: close)...])
            name = inner + rest
        }
        if let b = LabelTextParser.firstMatch(#"\[([^\]]+)\]"#, in: name) {
            p.brand = b[1].trimmingCharacters(in: .whitespaces)
            name = name.replacingOccurrences(of: b[0], with: "")
        }
        if let m = LabelTextParser.firstMatch(#"(\d+(?:\.\d+)?)\s*(MG|MCG|G|ML|UNT|UNITS?|%|MEQ|MG/ML|MG/\d+\s?ML)\b"#, in: name.uppercased()) {
            p.strength = Double(m[1])
            let u = m[2].lowercased()
            p.unit = u.hasPrefix("unt") || u.hasPrefix("unit") ? "unit" : u.replacingOccurrences(of: "ml", with: "mL")
        }
        if let m = LabelTextParser.firstMatch(#"^\s*([A-Za-z][A-Za-z ,\-/]*?)\s+\d"#, in: name) {
            p.ingredient = m[1].trimmingCharacters(in: CharacterSet(charactersIn: " ,/-")).lowercased()
        } else {
            let words = name.split(separator: " ").prefix { !$0.contains(where: \.isNumber) }
            let s = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { p.ingredient = s.lowercased() }
        }
        p.form = form(from: name)
        return p
    }

    public static func form(from text: String) -> MedicationForm? {
        let t = text.lowercased()
        let table: [(String, MedicationForm)] = [
            ("softgel", .softgel), ("soft gel", .softgel), ("capsule", .capsule), ("tablet", .tablet), ("caplet", .tablet),
            ("inhal", .inhaler), ("transdermal", .patch), ("patch", .patch), ("injec", .injection), ("syringe", .injection),
            ("pen injector", .injection), ("ophthalmic", .drops), ("otic", .drops), ("drops", .drops), ("nasal spray", .spray),
            ("spray", .spray), ("solution", .liquid), ("suspension", .liquid), ("syrup", .liquid), ("elixir", .liquid),
            ("liquid", .liquid), ("cream", .topical), ("ointment", .topical), ("gel", .topical), ("lotion", .topical),
            ("topical", .topical), ("powder", .powder), ("granules", .powder),
        ]
        return table.first { t.contains($0.0) }?.1
    }
}
