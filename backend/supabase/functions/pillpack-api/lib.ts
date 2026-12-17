// Pure helpers for pillpack-drugs (no network, no Deno APIs) so they can be unit-tested.

export type DrugSuggestion = {
  rxcui: string;
  name: string;
  tty?: string;
  kind: "ingredient" | "brand" | "clinical_drug" | "branded_drug" | "pack" | "other";
};

const TTY_KIND: Record<string, DrugSuggestion["kind"]> = {
  IN: "ingredient",
  PIN: "ingredient",
  MIN: "ingredient",
  BN: "brand",
  SCD: "clinical_drug",
  SBD: "branded_drug",
  GPCK: "pack",
  BPCK: "pack",
};

export function kindForTty(tty: string | undefined): DrugSuggestion["kind"] {
  return (tty && TTY_KIND[tty]) || "other";
}

/** Products (with strength and form) from RxNorm drugs.json. Brand products first. */
export function parseRxNormDrugs(json: unknown): DrugSuggestion[] {
  const groups = (json as { drugGroup?: { conceptGroup?: Array<{ tty?: string; conceptProperties?: Array<{ rxcui: string; name: string; synonym?: string; tty?: string }> }> } })
    ?.drugGroup?.conceptGroup ?? [];
  const out: DrugSuggestion[] = [];
  const seen = new Set<string>();
  for (const tty of ["SBD", "SCD", "BPCK", "GPCK"]) {
    for (const g of groups) {
      if (g.tty !== tty) continue;
      for (const c of g.conceptProperties ?? []) {
        if (!c.rxcui || seen.has(c.rxcui)) continue;
        seen.add(c.rxcui);
        out.push({ rxcui: c.rxcui, name: c.name, tty, kind: kindForTty(tty) });
      }
    }
  }
  return out;
}

/** Candidates from RxNorm approximateTerm.json (used for type-ahead). */
export function parseApproximate(json: unknown): Array<{ rxcui: string; score: number; name?: string }> {
  const list = (json as { approximateGroup?: { candidate?: Array<{ rxcui?: string; score?: string; name?: string; source?: string }> } })
    ?.approximateGroup?.candidate ?? [];
  const out: Array<{ rxcui: string; score: number; name?: string }> = [];
  const seen = new Set<string>();
  for (const c of list) {
    if (!c.rxcui || seen.has(c.rxcui)) continue;
    if (c.source && c.source !== "RXNORM") continue;
    seen.add(c.rxcui);
    out.push({ rxcui: c.rxcui, score: Number(c.score ?? 0), name: c.name });
  }
  return out;
}

/** Strips everything but digits. */
export function digitsOnly(s: string): string {
  return (s ?? "").replace(/\D/g, "");
}

/**
 * Turns a scanned barcode (UPC-A, EAN-13, GTIN-14 or a typed NDC) into the hyphenated
 * 10-digit NDC layouts it could be (4-4-2, 5-3-2, 5-4-1). US drug UPCs embed the 10-digit NDC:
 * UPC-A "3" + NDC10 + check digit.
 */
export function ndcCandidates(raw: string): string[] {
  let d = digitsOnly(raw);
  if (d.length === 14) d = d.slice(1); // GTIN-14 -> drop packaging indicator
  if (d.length === 13 && d.startsWith("0")) d = d.slice(1); // EAN-13 with leading 0 -> UPC-A
  let ndc10: string | null = null;
  if (d.length === 12 && d.startsWith("3")) ndc10 = d.slice(1, 11);
  else if (d.length === 10) ndc10 = d;
  else if (d.length === 11) {
    // 11-digit (5-4-2) billing format: one of the segments carries a leading zero.
    const out = new Set<string>();
    const [l, p, k] = [d.slice(0, 5), d.slice(5, 9), d.slice(9, 11)];
    if (l.startsWith("0")) out.add(`${l.slice(1)}-${p}-${k}`);
    if (p.startsWith("0")) out.add(`${l}-${p.slice(1)}-${k}`);
    if (k.startsWith("0")) out.add(`${l}-${p}-${k.slice(1)}`);
    return [...out];
  }
  if (!ndc10) return [];
  return [
    `${ndc10.slice(0, 4)}-${ndc10.slice(4, 8)}-${ndc10.slice(8)}`,
    `${ndc10.slice(0, 5)}-${ndc10.slice(5, 8)}-${ndc10.slice(8)}`,
    `${ndc10.slice(0, 5)}-${ndc10.slice(5, 9)}-${ndc10.slice(9)}`,
  ];
}

export type LabelSections = {
  boxed_warning?: string;
  indications?: string;
  dosage?: string;
  contraindications?: string;
  warnings?: string;
  precautions?: string;
  adverse_reactions?: string;
  drug_interactions?: string;
  patient_info?: string;
  pregnancy?: string;
};

const SECTION_FIELDS: Record<keyof LabelSections, string[]> = {
  boxed_warning: ["boxed_warning"],
  indications: ["indications_and_usage", "purpose"],
  dosage: ["dosage_and_administration", "directions"],
  contraindications: ["contraindications", "do_not_use"],
  warnings: ["warnings_and_cautions", "warnings"],
  precautions: ["precautions", "general_precautions", "ask_doctor", "ask_doctor_or_pharmacist", "stop_use"],
  adverse_reactions: ["adverse_reactions"],
  drug_interactions: ["drug_interactions"],
  patient_info: ["information_for_patients", "spl_patient_package_insert"],
  pregnancy: ["pregnancy", "pregnancy_or_breast_feeding"],
};

export function cleanLabelText(s: string, max = 6000): string {
  const t = s.replace(/\s+/g, " ").replace(/^\s*\d+(\.\d+)*\s+[A-Z][A-Z &]+\s/, "").trim();
  return t.length > max ? t.slice(0, max).replace(/\s+\S*$/, "") + " …" : t;
}

/** Picks the useful sections from one openFDA drug/label.json result. */
export function extractLabel(result: Record<string, unknown>): {
  set_id?: string;
  effective_time?: string;
  title?: string;
  generic_name?: string;
  brand_name?: string;
  sections: LabelSections;
} {
  const sections: LabelSections = {};
  for (const [key, fields] of Object.entries(SECTION_FIELDS) as Array<[keyof LabelSections, string[]]>) {
    const parts: string[] = [];
    for (const f of fields) {
      const v = result[f];
      if (Array.isArray(v)) parts.push(...v.filter((x) => typeof x === "string"));
    }
    if (parts.length) sections[key] = cleanLabelText(parts.join(" "));
  }
  const openfda = (result.openfda ?? {}) as Record<string, string[] | undefined>;
  return {
    set_id: typeof result.set_id === "string" ? result.set_id : undefined,
    effective_time: typeof result.effective_time === "string" ? result.effective_time : undefined,
    generic_name: openfda.generic_name?.[0],
    brand_name: openfda.brand_name?.[0],
    title: openfda.brand_name?.[0] ?? openfda.generic_name?.[0],
    sections,
  };
}

export function dailyMedURL(setId: string | undefined): string | undefined {
  return setId ? `https://dailymed.nlm.nih.gov/dailymed/drugInfo.cfm?setid=${encodeURIComponent(setId)}` : undefined;
}

/**
 * Finds sentences in a label's drug-interaction text that name another drug.
 * This is label text, not an interaction screening: absence of a mention means nothing.
 */
export function findMentions(interactionText: string, otherNames: string[]): Array<{ term: string; excerpt: string }> {
  const out: Array<{ term: string; excerpt: string }> = [];
  if (!interactionText) return out;
  const sentences = interactionText.split(/(?<=[.;])\s+/);
  for (const raw of otherNames) {
    const term = raw.trim().toLowerCase();
    if (term.length < 4) continue;
    const re = new RegExp(`\\b${term.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\b`, "i");
    const hit = sentences.find((s) => re.test(s));
    if (hit) out.push({ term: raw, excerpt: hit.length > 400 ? hit.slice(0, 400) + " …" : hit });
  }
  return out;
}

/** Ingredient names for an RxNorm concept (related.json?tty=IN+MIN). */
export function parseIngredients(json: unknown): string[] {
  const groups = (json as { relatedGroup?: { conceptGroup?: Array<{ conceptProperties?: Array<{ name: string }> }> } })
    ?.relatedGroup?.conceptGroup ?? [];
  const names = new Set<string>();
  for (const g of groups) for (const c of g.conceptProperties ?? []) if (c.name) names.add(c.name);
  return [...names];
}

export function normalizeQuery(q: unknown): string {
  return String(q ?? "").trim().replace(/\s+/g, " ").slice(0, 80);
}

// Imprint identification: openFDA indexes each label's "SPL product data elements", which lists
// ingredients and the imprint code (colour and shape words are not indexed, so they cannot narrow
// the search; the app shows them to the person for comparison). Results are possible matches only:
// many products share an imprint, and the person must confirm against the pill and the label.
export function imprintSearch(imprint: unknown): string | null {
  const code = String(imprint ?? "")
    .toUpperCase()
    .replace(/[^A-Z0-9 ]/g, " ")
    .trim()
    .split(/\s+/)
    .filter((t) => t.length > 0)
    .slice(0, 4);
  if (!code.length || code.join("").length < 2) return null;
  return code.map((t) => `spl_product_data_elements:${t}`).join("+AND+");
}

export function parseImprintResults(data: unknown): Array<{ name: string; generic_name?: string; rxcui?: string; set_id?: string; manufacturer?: string }> {
  const results = (data as { results?: Array<Record<string, unknown>> } | null)?.results ?? [];
  const out: Array<{ name: string; generic_name?: string; rxcui?: string; set_id?: string; manufacturer?: string }> = [];
  const seen = new Set<string>();
  for (const r of results) {
    const o = (r.openfda ?? {}) as Record<string, string[] | undefined>;
    const name = o.brand_name?.[0] ?? o.generic_name?.[0];
    if (!name) continue;
    const key = `${name}|${o.manufacturer_name?.[0] ?? ""}`.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    out.push({ name, generic_name: o.generic_name?.[0], rxcui: o.rxcui?.[0], set_id: r.set_id as string | undefined, manufacturer: o.manufacturer_name?.[0] });
  }
  return out.slice(0, 15);
}
