import Foundation

struct SourceRef: Decodable, Hashable {
    let name: String
    let url: String
}

struct DrugSuggestion: Decodable, Hashable, Identifiable {
    let rxcui: String
    let name: String
    let tty: String?
    var id: String { rxcui }

    /// Ingredient and brand concepts are what people search for; dose-form groups are noise.
    var isUseful: Bool { ["IN", "PIN", "MIN", "BN", "SCD", "SBD", "GPCK", "BPCK"].contains(tty ?? "") }
}

struct SuggestResponse: Decodable {
    let results: [DrugSuggestion]
    let suggestions: [String]?
    let source: SourceRef?
}

struct ProductsResponse: Decodable {
    let results: [DrugSuggestion]
    let source: SourceRef?
}

struct NDCProduct: Decodable, Hashable {
    let ndc: String
    let brand_name: String?
    let generic_name: String?
    let dosage_form: String?
    let strength: String?
    let labeler: String?
    let rxcui: [String]?
}

struct NDCResponse: Decodable {
    let found: Bool
    let product: NDCProduct?
    let candidates: [String]?
    let reason: String?
}

struct LabelSections: Decodable, Hashable {
    let boxed_warning: String?
    let indications: String?
    let dosage: String?
    let contraindications: String?
    let warnings: String?
    let precautions: String?
    let adverse_reactions: String?
    let drug_interactions: String?
    let patient_info: String?
    let pregnancy: String?

    var ordered: [(String, String)] {
        [("Boxed warning", boxed_warning), ("Uses", indications), ("How to take it (label)", dosage),
         ("Do not use if", contraindications), ("Warnings", warnings), ("Precautions", precautions),
         ("Side effects", adverse_reactions), ("Interactions (label text)", drug_interactions),
         ("Patient information", patient_info), ("Pregnancy and breastfeeding", pregnancy)]
            .compactMap { t, v in v.map { (t, $0) } }
    }
}

struct LabelResponse: Decodable {
    let found: Bool
    let title: String?
    let generic_name: String?
    let brand_name: String?
    let effective_time: String?
    let sections: LabelSections?
    let dailymed_url: String?
    let source: SourceRef?
    let disclaimer: String?
}

struct ImprintMatch: Decodable, Hashable, Identifiable {
    let name: String
    let generic_name: String?
    let rxcui: String?
    let set_id: String?
    let manufacturer: String?
    var id: String { (set_id ?? "") + name + (manufacturer ?? "") }
}

struct ImprintResponse: Decodable {
    let results: [ImprintMatch]
    let reason: String?
    let disclaimer: String?
}

struct InteractionResponse: Decodable {
    struct Screening: Decodable {
        let status: String          // checked | unavailable | incomplete | error
        let provider: String?
        let message: String?
        let interactions: JSONValue?
    }
    struct Mention: Decodable, Hashable, Identifiable {
        let label_of: String
        let mentions: String
        let excerpt: String
        let source_url: String?
        var id: String { label_of + "|" + mentions }
    }
    let screening: Screening
    let label_mentions: [Mention]
    let disclaimer: String?
}

struct ServerStatus: Decodable {
    let ai_available: Bool
    let interaction_screening: String?
}

struct AISummary: Decodable {
    let title: String
    let summary: String
    let highlights: [String]
    let questions_for_clinician: [String]
    let caveats: [String]
    let model: String?
}

/// Public drug data (RxNorm, openFDA, DailyMed) through the pillpack-api Edge Function. Requests
/// contain only the drug names or codes being looked up, never the person's records.
@MainActor
final class DrugAPI {
    private let client: SupabaseClient
    init(client: SupabaseClient) { self.client = client }

    func status() async throws -> ServerStatus { try await client.function(["action": "status"]) }

    func suggest(_ q: String) async throws -> SuggestResponse { try await client.function(["action": "suggest", "query": q]) }

    func products(_ q: String) async throws -> ProductsResponse { try await client.function(["action": "products", "query": q]) }

    func ndc(_ code: String) async throws -> NDCResponse { try await client.function(["action": "ndc", "code": code]) }

    func label(rxcui: String?, name: String) async throws -> LabelResponse {
        var body: [String: Any] = ["action": "label", "name": name]
        if let rxcui { body["rxcui"] = rxcui }
        return try await client.function(body)
    }

    func imprint(_ code: String) async throws -> ImprintResponse { try await client.function(["action": "imprint", "imprint": code]) }

    func interactions(_ meds: [(name: String, rxcui: String?)]) async throws -> InteractionResponse {
        let items: [[String: Any]] = meds.map { m in
            var d: [String: Any] = ["name": m.name]
            if let r = m.rxcui { d["rxcui"] = r }
            return d
        }
        return try await client.function(["action": "interactions", "items": items])
    }

    /// Sends only aggregated statistics (numbers and labels), after explicit consent.
    func aiSummary(stats: [String: Any], kind: String, consentVersion: String) async throws -> AISummary {
        try await client.function(["action": "ai_summary", "stats": stats, "kind": kind, "consent_version": consentVersion])
    }

    func deleteCloudData(deleteLogin: Bool) async throws {
        let _: JSONValue = try await client.function(["action": "delete_account", "delete_login": deleteLogin])
    }
}
