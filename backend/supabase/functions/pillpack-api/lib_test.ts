import { assertEquals, assert } from "jsr:@std/assert@1";
import {
  imprintSearch,
  parseImprintResults,
  cleanLabelText,
  dailyMedURL,
  extractLabel,
  findMentions,
  ndcCandidates,
  parseApproximate,
  parseIngredients,
  parseRxNormDrugs,
} from "./lib.ts";

Deno.test("UPC-A drug barcode yields the three NDC layouts", () => {
  // UPC-A 3 + 0093-7180-56 + check digit
  assertEquals(ndcCandidates("300937180567"), ["0093-7180-56", "00937-180-56", "00937-1805-6"]);
});

Deno.test("EAN-13 and GTIN-14 are reduced to the embedded NDC", () => {
  assertEquals(ndcCandidates("0300937180567")[0], "0093-7180-56");
  assertEquals(ndcCandidates("00300937180567")[0], "0093-7180-56");
});

Deno.test("11-digit billing NDC drops the padding zero", () => {
  assertEquals(ndcCandidates("00093718056"), ["0093-7180-56"]);
  assertEquals(ndcCandidates("12345012301").includes("12345-123-01"), true);
});

Deno.test("non-drug barcodes give no candidates", () => {
  assertEquals(ndcCandidates("012345678905"), []);
  assertEquals(ndcCandidates("abc"), []);
});

Deno.test("RxNorm products list branded first then clinical, without duplicates", () => {
  const json = {
    drugGroup: {
      conceptGroup: [
        { tty: "SCD", conceptProperties: [{ rxcui: "312940", name: "sertraline 50 MG Oral Tablet" }] },
        { tty: "SBD", conceptProperties: [{ rxcui: "208161", name: "sertraline 50 MG Oral Tablet [Zoloft]" }] },
        { tty: "SBD", conceptProperties: [{ rxcui: "208161", name: "dup" }] },
      ],
    },
  };
  const r = parseRxNormDrugs(json);
  assertEquals(r.map((x) => x.rxcui), ["208161", "312940"]);
  assertEquals(r[0].kind, "branded_drug");
});

Deno.test("approximate candidates keep RxNorm sources only", () => {
  const r = parseApproximate({
    approximateGroup: { candidate: [
      { rxcui: "36437", score: "10", source: "RXNORM", name: "sertraline" },
      { rxcui: "36437", score: "9", source: "RXNORM" },
      { rxcui: "999", score: "8", source: "MMSL" },
    ] },
  });
  assertEquals(r, [{ rxcui: "36437", score: 10, name: "sertraline" }]);
});

Deno.test("label extraction picks sections and builds a DailyMed link", () => {
  const label = extractLabel({
    set_id: "abc-123",
    effective_time: "20240101",
    indications_and_usage: ["1 INDICATIONS AND USAGE Sertraline is indicated for   major depressive disorder."],
    drug_interactions: ["7 DRUG INTERACTIONS Avoid use with pimozide. Monitor with warfarin."],
    openfda: { brand_name: ["Zoloft"], generic_name: ["SERTRALINE HYDROCHLORIDE"] },
  });
  assertEquals(label.title, "Zoloft");
  assert(label.sections.indications?.startsWith("Sertraline is indicated"));
  assertEquals(dailyMedURL(label.set_id), "https://dailymed.nlm.nih.gov/dailymed/drugInfo.cfm?setid=abc-123");
});

Deno.test("long label text is cut on a word boundary", () => {
  const t = cleanLabelText("word ".repeat(3000), 100);
  assert(t.length <= 102 && t.endsWith("…"));
});

Deno.test("mentions are found by whole word, short terms ignored", () => {
  const text = "Avoid use with pimozide. Monitor INR with warfarin; bleeding risk.";
  assertEquals(findMentions(text, ["Warfarin", "ASA", "pimozide", "lithium"]).map((m) => m.term), ["Warfarin", "pimozide"]);
  assertEquals(findMentions(text, ["warfar"]).length, 0);
});

Deno.test("ingredients parsed from related.json", () => {
  assertEquals(parseIngredients({ relatedGroup: { conceptGroup: [{ conceptProperties: [{ name: "sertraline" }] }, {}] } }), ["sertraline"]);
});

import { sanitizeStats, validateAIOutput } from "./ai.ts";

Deno.test("AI output with dosage advice is discarded", () => {
  const base = { title: "Week", summary: "You took 90% of doses.", highlights: [], questions_for_clinician: [], caveats: [] };
  assert(validateAIOutput(base) !== null);
  assertEquals(validateAIOutput({ ...base, summary: "You should stop taking sertraline." }), null);
  assertEquals(validateAIOutput({ ...base, highlights: ["Consider increasing your dose."] }), null);
  assertEquals(validateAIOutput({ title: "", summary: "x" }), null);
});

Deno.test("AI output always carries a not-medical-advice caveat", () => {
  const out = validateAIOutput({ title: "Week", summary: "Fine.", highlights: [], questions_for_clinician: [], caveats: [] });
  assert(out!.caveats.some((c) => /not medical advice/i.test(c)));
});

Deno.test("statistics are stripped of free text before reaching the model", () => {
  const s = sanitizeStats({ adherence: 0.91234, note: "private diary", meds: [{ name: "x", notes: "secret" }] }) as Record<string, unknown>;
  assertEquals(s.adherence, 0.912);
  assertEquals("note" in s, false);
  assertEquals(JSON.stringify(s).includes("secret"), false);
});

Deno.test("imprintSearch builds an AND query of imprint tokens only", () => {
  assertEquals(imprintSearch("l484"), "spl_product_data_elements:L484");
  assertEquals(imprintSearch("M 30"), "spl_product_data_elements:M+AND+spl_product_data_elements:30");
  assertEquals(imprintSearch("\"; drop"), "spl_product_data_elements:DROP");
  assertEquals(imprintSearch(""), null);
  assertEquals(imprintSearch("a"), null);
});

Deno.test("parseImprintResults de-duplicates by name and maker", () => {
  const r = parseImprintResults({ results: [
    { set_id: "1", openfda: { brand_name: ["Tylenol"], generic_name: ["ACETAMINOPHEN"], manufacturer_name: ["A"] } },
    { set_id: "2", openfda: { brand_name: ["Tylenol"], manufacturer_name: ["A"] } },
    { set_id: "3", openfda: {} },
  ] });
  assertEquals(r.length, 1);
  assertEquals(r[0].set_id, "1");
});

import { openAIRequestBody, parseOpenAIResponse } from "./ai.ts";

Deno.test("openAIRequestBody uses strict JSON schema and does not store", () => {
  const b = openAIRequestBody("m", "weekly_summary", { adherence_rate: 0.9 });
  assertEquals(b.store, false);
  assertEquals(b.response_format.json_schema.strict, true);
  assertEquals(b.messages[0].role, "system");
  assertEquals(b.messages[1].content.includes("0.9"), true);
});

Deno.test("parseOpenAIResponse handles success, refusal, truncation and bad JSON", () => {
  const ok = parseOpenAIResponse({ model: "m1", choices: [{ finish_reason: "stop", message: { content: '{"title":"t"}' } }] });
  assertEquals(ok, { ok: true, parsed: { title: "t" }, model: "m1" });
  assertEquals(parseOpenAIResponse({ choices: [{ message: { content: null, refusal: "no" } }] }), { ok: false, reason: "refused" });
  assertEquals(parseOpenAIResponse({ choices: [{ finish_reason: "length", message: { content: "{" } }] }), { ok: false, reason: "truncated" });
  assertEquals(parseOpenAIResponse({ choices: [{ finish_reason: "stop", message: { content: "nope" } }] }), { ok: false, reason: "bad_output" });
  assertEquals(parseOpenAIResponse({}), { ok: false, reason: "bad_output" });
});
