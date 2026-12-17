// pillpack-api: server-side integrations for the Pillpack iOS app.
//
//   POST { "action": "status" }                                  capability flags (no auth needed beyond the anon key)
//   POST { "action": "suggest",  "query": "sertr" }              RxNorm type-ahead (NLM)
//   POST { "action": "products", "query": "sertraline" }         RxNorm products with strength/form
//   POST { "action": "ndc",      "code": "300937180567" }        barcode / NDC -> product (openFDA NDC directory)
//   POST { "action": "label",    "rxcui": "312940", "name": "" } FDA label sections (openFDA, DailyMed link)
//   POST { "action": "imprint",  "imprint": "L484" }          possible matches (unverified)
//   POST { "action": "interactions", "items": [{rxcui,name}] }   screening via a configured provider + label mentions
//   POST { "action": "ai_summary", ... }                         signed-in + consent: narrate on-device statistics
//   POST { "action": "delete_account", "delete_login": bool }    signed-in: remove all Pillpack data and photos
//
// No user health data is stored by this function. Drug lookups are public data, cached in
// pillpack.drug_cache. AI calls send only the aggregated statistics the app computed, after the
// person opted in, and are rate limited per person per day.

import postgres from "npm:postgres@3.4.5";
import {
  dailyMedURL,
  extractLabel,
  findMentions,
  imprintSearch,
  ndcCandidates,
  normalizeQuery,
  parseApproximate,
  parseImprintResults,
  parseIngredients,
  parseRxNormDrugs,
} from "./lib.ts";
import { OPENAI_URL, openAIRequestBody, parseOpenAIResponse, sanitizeStats, validateAIOutput } from "./ai.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const DB_URL = Deno.env.get("SUPABASE_DB_URL")!;
// Dedicated OpenAI project key for Pillpack only (set in Supabase Edge Function secrets).
const OPENAI_KEY = Deno.env.get("PILLPACK_OPENAI_API_KEY") ?? "";
const OPENAI_MODEL = Deno.env.get("PILLPACK_OPENAI_MODEL") || "gpt-5-mini";
const DRUGBANK_KEY = Deno.env.get("PILLPACK_DRUGBANK_API_KEY") ?? "";

const RXNAV = "https://rxnav.nlm.nih.gov/REST";
const OPENFDA = "https://api.fda.gov/drug";
const AI_DAILY_LIMIT = 12;
const LOOKUP_PER_MINUTE = 60;
const SOURCE_RXNORM = { name: "RxNorm, U.S. National Library of Medicine", url: "https://www.nlm.nih.gov/research/umls/rxnorm/" };
const SOURCE_OPENFDA = { name: "openFDA, U.S. Food and Drug Administration", url: "https://open.fda.gov/apis/drug/" };

const sql = postgres(DB_URL, { prepare: false, max: 2, idle_timeout: 20 });

const headers = { "Content-Type": "application/json", "Cache-Control": "no-store" };
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });
const fail = (status: number, code: string, message: string) => json({ error: { code, message } }, status);

class HttpError extends Error {
  constructor(public status: number, public code: string, message: string) {
    super(message);
  }
}

// ---------------------------------------------------------------------------- auth + limits

async function currentUser(req: Request): Promise<{ id: string } | null> {
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return null;
  const res = await fetch(`${SUPABASE_URL}/auth/v1/user`, { headers: { Authorization: auth, apikey: ANON_KEY } });
  if (!res.ok) return null; // anon key or expired token: treated as signed out
  const user = await res.json();
  return typeof user?.id === "string" ? { id: user.id } : null;
}

const anonHits = new Map<string, { start: number; n: number }>();

async function rateLimit(user: { id: string } | null, req: Request, bucket: string, perMinute: number) {
  if (user) {
    const rows = await sql`
      insert into pillpack.api_rate (user_id, bucket, window_start, calls)
      values (${user.id}, ${bucket}, now(), 1)
      on conflict (user_id, bucket) do update set
        calls = case when pillpack.api_rate.window_start < now() - interval '1 minute' then 1 else pillpack.api_rate.calls + 1 end,
        window_start = case when pillpack.api_rate.window_start < now() - interval '1 minute' then now() else pillpack.api_rate.window_start end
      returning calls`;
    if (rows[0].calls > perMinute) throw new HttpError(429, "rate_limited", "Too many lookups. Try again in a minute.");
    return;
  }
  const ip = (req.headers.get("x-forwarded-for") ?? "unknown").split(",")[0].trim();
  const now = Date.now();
  const hit = anonHits.get(ip);
  if (!hit || now - hit.start > 60_000) anonHits.set(ip, { start: now, n: 1 });
  else if (++hit.n > perMinute) throw new HttpError(429, "rate_limited", "Too many lookups. Try again in a minute.");
}

// ---------------------------------------------------------------------------- cache + fetch

async function cached<T>(key: string, maxAgeDays: number, load: () => Promise<T>): Promise<T> {
  const rows = await sql`select payload from pillpack.drug_cache
    where key = ${key} and fetched_at > now() - make_interval(days => ${maxAgeDays})`;
  if (rows.length) return rows[0].payload as T;
  const fresh = await load();
  await sql`insert into pillpack.drug_cache (key, payload, fetched_at) values (${key}, ${sql.json(fresh as never)}, now())
    on conflict (key) do update set payload = excluded.payload, fetched_at = now()`;
  return fresh;
}

async function getJSON(url: string): Promise<unknown | null> {
  const res = await fetch(url, { signal: AbortSignal.timeout(9000), headers: { Accept: "application/json" } });
  if (res.status === 404) return null;
  if (!res.ok) throw new HttpError(502, "upstream_error", `Drug data source returned ${res.status}. Try again later.`);
  return res.json();
}

// ---------------------------------------------------------------------------- lookups

async function suggest(query: string) {
  if (query.length < 2) return { results: [], source: SOURCE_RXNORM };
  return cached(`suggest:${query.toLowerCase()}`, 14, async () => {
    const approx = parseApproximate(await getJSON(`${RXNAV}/approximateTerm.json?term=${encodeURIComponent(query)}&maxEntries=12&option=1`));
    const results: Array<{ rxcui: string; name: string; tty?: string }> = [];
    const seenNames = new Set<string>();
    for (const c of approx.slice(0, 12)) {
      const props = (await getJSON(`${RXNAV}/rxcui/${c.rxcui}/properties.json`)) as { properties?: { name?: string; tty?: string } } | null;
      const name = props?.properties?.name;
      if (!name || seenNames.has(name.toLowerCase())) continue;
      seenNames.add(name.toLowerCase());
      results.push({ rxcui: c.rxcui, name, tty: props?.properties?.tty });
      if (results.length >= 8) break;
    }
    const spelling = results.length
      ? []
      : (((await getJSON(`${RXNAV}/spellingsuggestions.json?name=${encodeURIComponent(query)}`)) as { suggestionGroup?: { suggestionList?: { suggestion?: string[] } } } | null)
          ?.suggestionGroup?.suggestionList?.suggestion ?? []).slice(0, 5);
    return { results, suggestions: spelling, source: SOURCE_RXNORM };
  });
}

async function products(query: string) {
  if (query.length < 2) return { results: [], source: SOURCE_RXNORM };
  return cached(`products:${query.toLowerCase()}`, 14, async () => {
    let results = parseRxNormDrugs(await getJSON(`${RXNAV}/drugs.json?name=${encodeURIComponent(query)}`));
    if (!results.length) {
      const approx = parseApproximate(await getJSON(`${RXNAV}/approximateTerm.json?term=${encodeURIComponent(query)}&maxEntries=1`));
      if (approx[0]) {
        const props = (await getJSON(`${RXNAV}/rxcui/${approx[0].rxcui}/properties.json`)) as { properties?: { name?: string } } | null;
        if (props?.properties?.name) {
          results = parseRxNormDrugs(await getJSON(`${RXNAV}/drugs.json?name=${encodeURIComponent(props.properties.name)}`));
        }
      }
    }
    return { results: results.slice(0, 40), source: SOURCE_RXNORM };
  });
}

type NdcProduct = {
  ndc: string;
  brand_name?: string;
  generic_name?: string;
  dosage_form?: string;
  route?: string[];
  strength?: string;
  labeler?: string;
  rxcui?: string[];
  marketing_category?: string;
};

async function ndcLookup(code: string) {
  const candidates = ndcCandidates(code);
  if (!candidates.length) return { found: false, candidates, reason: "This barcode does not contain a U.S. National Drug Code." };
  return cached(`ndc:${candidates.join(",")}`, 30, async () => {
    for (const ndc of candidates) {
      const data = (await getJSON(`${OPENFDA}/ndc.json?search=packaging.package_ndc:"${ndc}"&limit=1`)) as { results?: Array<Record<string, unknown>> } | null;
      const r = data?.results?.[0];
      if (!r) continue;
      const ingredients = (r.active_ingredients as Array<{ name: string; strength: string }> | undefined) ?? [];
      const openfda = (r.openfda ?? {}) as Record<string, string[]>;
      const product: NdcProduct = {
        ndc,
        brand_name: r.brand_name as string | undefined,
        generic_name: r.generic_name as string | undefined,
        dosage_form: r.dosage_form as string | undefined,
        route: r.route as string[] | undefined,
        strength: ingredients.map((i) => `${i.name} ${i.strength}`).join(", ") || undefined,
        labeler: r.labeler_name as string | undefined,
        rxcui: openfda.rxcui,
        marketing_category: r.marketing_category as string | undefined,
      };
      return { found: true, product, candidates, source: SOURCE_OPENFDA };
    }
    return { found: false, candidates, reason: "No product with this code is listed in the FDA NDC Directory." };
  });
}

async function labelFor(rxcui: string | undefined, name: string | undefined) {
  const key = `label:${rxcui ?? ""}:${(name ?? "").toLowerCase()}`;
  return cached(key, 30, async () => {
    const searches: string[] = [];
    if (rxcui && /^\d{1,10}$/.test(rxcui)) searches.push(`openfda.rxcui:"${rxcui}"`);
    if (name) {
      const n = name.replace(/["\\]/g, "").slice(0, 60);
      searches.push(`openfda.generic_name:"${n}"`, `openfda.brand_name:"${n}"`);
    }
    for (const s of searches) {
      const data = (await getJSON(`${OPENFDA}/label.json?search=${encodeURIComponent(s)}&limit=1`)) as { results?: Array<Record<string, unknown>> } | null;
      const r = data?.results?.[0];
      if (!r) continue;
      const label = extractLabel(r);
      return {
        found: true,
        ...label,
        dailymed_url: dailyMedURL(label.set_id),
        source: SOURCE_OPENFDA,
        disclaimer:
          "Text from the official FDA drug label as published by openFDA. It is not personal medical advice; your prescriber and pharmacist know your situation.",
      };
    }
    return { found: false, source: SOURCE_OPENFDA };
  });
}

async function imprintLookup(imprint: unknown) {
  const search = imprintSearch(imprint);
  if (!search) return { results: [], reason: "Enter the letters and numbers printed on the pill." };
  return cached(`imprint:${search}`, 30, async () => {
    const data = await getJSON(`${OPENFDA}/label.json?search=${search}&limit=25`);
    return {
      results: parseImprintResults(data),
      source: SOURCE_OPENFDA,
      disclaimer:
        "Possible matches only. Different products can share an imprint. Compare with your pharmacy label and ask your pharmacist before relying on this.",
    };
  });
}

async function ingredientsFor(rxcui: string | undefined, fallback: string): Promise<string[]> {
  if (!rxcui) return [fallback];
  const names = await cached(`ingredients:${rxcui}`, 60, async () =>
    parseIngredients(await getJSON(`${RXNAV}/rxcui/${rxcui}/related.json?tty=IN+MIN`)));
  return names.length ? names : [fallback];
}

async function interactions(items: Array<{ rxcui?: string; name: string }>) {
  const clean = items
    .filter((i) => i && typeof i.name === "string" && i.name.trim())
    .slice(0, 20)
    .map((i) => ({ rxcui: typeof i.rxcui === "string" ? i.rxcui : undefined, name: i.name.trim().slice(0, 80) }));
  if (clean.length < 2) throw new HttpError(400, "bad_request", "Add at least two medications to check.");

  // 1) Validated screening, only if a licensed provider is configured.
  let screening: Record<string, unknown> = {
    status: "unavailable",
    provider: null,
    message:
      "A verified drug-interaction screening is not available in this build. No licensed interaction database is configured, and RxNorm/openFDA do not provide comprehensive screening. Ask your pharmacist to review your full list.",
  };
  if (DRUGBANK_KEY) {
    const rxcuis = clean.map((i) => i.rxcui).filter(Boolean);
    if (rxcuis.length >= 2) {
      try {
        const res = await fetch(`https://api.drugbank.com/v1/us/ddi?rxcui=${rxcuis.join(",")}`, {
          headers: { Authorization: DRUGBANK_KEY, Accept: "application/json" },
          signal: AbortSignal.timeout(10000),
        });
        if (res.ok) {
          const body = await res.json();
          screening = { status: "checked", provider: "DrugBank", checked_rxcuis: rxcuis, interactions: body?.interactions ?? body };
        } else {
          screening = { status: "error", provider: "DrugBank", message: `The interaction provider returned ${res.status}. The check did not complete.` };
        }
      } catch {
        screening = { status: "error", provider: "DrugBank", message: "The interaction provider could not be reached. The check did not complete." };
      }
    } else {
      screening = { status: "incomplete", provider: "DrugBank", message: "Some medications have no RxNorm identifier, so they could not be screened." };
    }
  }

  // 2) What the official labels themselves say (label text, never a screening).
  const ingredientLists = await Promise.all(clean.map((i) => ingredientsFor(i.rxcui, i.name)));
  const labels = await Promise.all(clean.map((i) => labelFor(i.rxcui, i.name)));
  const mentions: Array<Record<string, unknown>> = [];
  clean.forEach((item, a) => {
    const label = labels[a] as { found: boolean; sections?: { drug_interactions?: string; warnings?: string }; dailymed_url?: string };
    if (!label.found) return;
    const text = [label.sections?.drug_interactions, label.sections?.warnings].filter(Boolean).join(" ");
    clean.forEach((other, b) => {
      if (a === b) return;
      const found = findMentions(text, ingredientLists[b]);
      if (found.length) {
        mentions.push({ label_of: item.name, mentions: other.name, excerpt: found[0].excerpt, source_url: label.dailymed_url });
      }
    });
  });

  return {
    screening,
    label_mentions: mentions,
    labels_checked: clean.map((i, k) => ({ name: i.name, label_found: (labels[k] as { found: boolean }).found })),
    sources: [SOURCE_RXNORM, SOURCE_OPENFDA],
    disclaimer:
      "Label mentions are sentences from FDA labels that name another medicine on your list. They are not a complete interaction check, and no mention does not mean no interaction.",
  };
}

// ---------------------------------------------------------------------------- AI narrative

async function aiSummary(user: { id: string }, body: Record<string, unknown>) {
  if (!OPENAI_KEY) throw new HttpError(503, "ai_unavailable", "AI summaries are not configured on this server.");
  const consentVersion = typeof body.consent_version === "string" ? body.consent_version.slice(0, 32) : "";
  if (!consentVersion) throw new HttpError(403, "consent_required", "Turn on AI summaries in Privacy settings first.");

  const used = await sql`
    insert into pillpack.ai_usage (user_id, day, calls) values (${user.id}, current_date, 1)
    on conflict (user_id, day) do update set calls = pillpack.ai_usage.calls + 1
    returning calls`;
  if (used[0].calls > AI_DAILY_LIMIT) throw new HttpError(429, "rate_limited", "Daily AI summary limit reached. Your statistics are still available.");

  // Server-side consent record (audit trail), even for people who do not use cloud sync.
  await sql`insert into pillpack.consents (id, user_id, kind, granted, policy_version, recorded_at, updated_at)
            select gen_random_uuid(), ${user.id}, 'ai_insights', true, ${consentVersion}, now(), now()
            where not exists (select 1 from pillpack.consents where user_id = ${user.id} and kind = 'ai_insights'
                              and policy_version = ${consentVersion} and granted and deleted_at is null)`;

  const stats = sanitizeStats(body.stats);
  const kind = body.kind === "monthly_summary" ? "monthly_summary" : body.kind === "appointment_questions" ? "appointment_questions" : "weekly_summary";

  const res = await fetch(OPENAI_URL, {
    method: "POST",
    headers: { Authorization: `Bearer ${OPENAI_KEY}`, "Content-Type": "application/json" },
    body: JSON.stringify(openAIRequestBody(OPENAI_MODEL, kind, stats)),
    signal: AbortSignal.timeout(90_000),
  }).catch(() => null);
  if (!res) throw new HttpError(504, "ai_timeout", "The AI service did not answer in time. Your statistics are unaffected.");
  if (!res.ok) {
    // Never log the request (it contains health statistics); the status code is enough.
    console.warn(`openai status ${res.status}`);
    const code = res.status === 429 ? 503 : 502;
    throw new HttpError(code, "ai_unavailable", "The AI service is unavailable right now. Your statistics are unaffected.");
  }
  const result = parseOpenAIResponse(await res.json());
  if (!result.ok) {
    if (result.reason === "refused") throw new HttpError(422, "ai_declined", "The AI service declined to summarise this data.");
    throw new HttpError(502, "ai_bad_output", "The AI summary could not be read. Your statistics are unaffected.");
  }
  const parsed = result.parsed;
  const output = validateAIOutput(parsed);
  if (!output) throw new HttpError(502, "ai_bad_output", "The AI summary did not pass safety checks and was discarded.");
  return { ...output, model: result.model, method: "ai_narrative", generated_at: new Date().toISOString() };
}

// ---------------------------------------------------------------------------- account deletion

async function deleteAccount(user: { id: string }, deleteLogin: boolean) {
  // Photos: list and remove everything under "<uid>/" in the private bucket.
  const list = await fetch(`${SUPABASE_URL}/storage/v1/object/list/pillpack-photos`, {
    method: "POST",
    headers: { Authorization: `Bearer ${SERVICE_KEY}`, apikey: SERVICE_KEY, "Content-Type": "application/json" },
    body: JSON.stringify({ prefix: `${user.id}/`, limit: 1000 }),
  });
  let photosRemoved = 0;
  if (list.ok) {
    const objects = (await list.json()) as Array<{ name: string }>;
    const prefixes = objects.map((o) => `${user.id}/${o.name}`);
    if (prefixes.length) {
      const del = await fetch(`${SUPABASE_URL}/storage/v1/object/pillpack-photos`, {
        method: "DELETE",
        headers: { Authorization: `Bearer ${SERVICE_KEY}`, apikey: SERVICE_KEY, "Content-Type": "application/json" },
        body: JSON.stringify({ prefixes }),
      });
      if (del.ok) photosRemoved = prefixes.length;
    }
  }

  // Rows: every Pillpack table, children first. Other apps' data is not touched.
  let rows = 0;
  await sql.begin(async (tx) => {
    for (const t of [
      "inventory_transactions", "symptoms", "health_observations", "dose_events", "refills", "medication_changes",
      "reminder_configs", "medication_schedules", "journal_entries", "medications", "generated_insights", "consents",
      "user_preferences", "profiles", "ai_usage", "api_rate",
    ]) {
      const r = await tx`delete from ${tx("pillpack." + t)} where user_id = ${user.id}`;
      rows += r.count;
    }
  });

  let loginDeleted = false;
  if (deleteLogin) {
    const res = await fetch(`${SUPABASE_URL}/auth/v1/admin/users/${user.id}`, {
      method: "DELETE",
      headers: { Authorization: `Bearer ${SERVICE_KEY}`, apikey: SERVICE_KEY },
    });
    loginDeleted = res.ok;
  }
  return { deleted_rows: rows, photos_removed: photosRemoved, login_deleted: loginDeleted };
}

// ---------------------------------------------------------------------------- router

Deno.serve(async (req) => {
  if (req.method !== "POST") return fail(405, "method_not_allowed", "Use POST.");
  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return fail(400, "bad_request", "Body must be JSON.");
  }
  try {
    const user = await currentUser(req);
    switch (body.action) {
      case "status":
        return json({
          ai_available: Boolean(OPENAI_KEY),
          interaction_screening: DRUGBANK_KEY ? "DrugBank" : null,
          signed_in: Boolean(user),
        });
      case "suggest":
        await rateLimit(user, req, "lookup", LOOKUP_PER_MINUTE);
        return json(await suggest(normalizeQuery(body.query)));
      case "products":
        await rateLimit(user, req, "lookup", LOOKUP_PER_MINUTE);
        return json(await products(normalizeQuery(body.query)));
      case "ndc":
        await rateLimit(user, req, "lookup", LOOKUP_PER_MINUTE);
        return json(await ndcLookup(String(body.code ?? "").slice(0, 32)));
      case "label":
        await rateLimit(user, req, "lookup", LOOKUP_PER_MINUTE);
        return json(await labelFor(typeof body.rxcui === "string" ? body.rxcui : undefined, normalizeQuery(body.name) || undefined));
      case "imprint":
        await rateLimit(user, req, "lookup", LOOKUP_PER_MINUTE);
        return json(await imprintLookup(body.imprint));
      case "interactions":
        await rateLimit(user, req, "lookup", 20);
        return json(await interactions(Array.isArray(body.items) ? body.items : []));
      case "ai_summary":
        if (!user) return fail(401, "sign_in_required", "Sign in to use AI summaries.");
        return json(await aiSummary(user, body));
      case "delete_account":
        if (!user) return fail(401, "sign_in_required", "Sign in to delete your cloud data.");
        return json(await deleteAccount(user, body.delete_login === true));
      default:
        return fail(400, "unknown_action", "Unknown action.");
    }
  } catch (e) {
    if (e instanceof HttpError) return fail(e.status, e.code, e.message);
    console.error("pillpack-api error", (e as Error)?.name); // never log request bodies (health data)
    return fail(500, "server_error", "Something went wrong. Try again.");
  }
});
