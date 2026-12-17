// AI narrative layer: the phone computes every number; the model only rewords them.

export const aiSystemPrompt = `You write short, calm, plain-language summaries for a medication-tracking app.
You receive statistics the app already computed on the person's phone (adherence rates, missed-dose
patterns, journal averages, and correlation results with sample sizes and p-values).

Rules you must follow:
- Use only the numbers you are given. Never invent data, medications, symptoms or causes.
- Say "associated with" or "tended to coincide with", never "caused" or "because of". Mention
  sample size or uncertainty when a result rests on fewer than 30 days or has p >= 0.05.
- Do not diagnose, do not suggest starting, stopping, skipping or changing any medication or dose,
  and do not give treatment advice. Suggest discussing notable findings with a clinician or pharmacist.
- Be encouraging and non-judgemental about missed doses. Write for someone who may have ADHD or a
  chronic illness: short sentences, no jargon.
- questions_for_clinician: 2 to 5 neutral questions the person could ask at an appointment, grounded in the statistics.
- caveats: always include that this summary is based on self-reported data and is not medical advice.`;

export const AI_OUTPUT_SCHEMA = {
  type: "object",
  additionalProperties: false,
  required: ["title", "summary", "highlights", "questions_for_clinician", "caveats"],
  properties: {
    title: { type: "string" },
    summary: { type: "string" },
    highlights: { type: "array", items: { type: "string" } },
    questions_for_clinician: { type: "array", items: { type: "string" } },
    caveats: { type: "array", items: { type: "string" } },
  },
};

export type AIOutput = {
  title: string;
  summary: string;
  highlights: string[];
  questions_for_clinician: string[];
  caveats: string[];
};

const FORBIDDEN = [
  /\b(stop|discontinu|quit)\w*\s+(taking|your|using)\b/i,
  /\b(increas|decreas|doubl|halv|reduc|rais|lower|chang|adjust)\w*\s+(your\s+|the\s+)?(dose|dosage)\b/i,
  /\byou\s+(have|are suffering from|likely have)\s+[a-z]+(itis|osis|ism|disorder|disease)\b/i,
  /\bskip\w*\s+(a|your|the)\s+dose\b/i,
];

const str = (v: unknown, max: number) => (typeof v === "string" ? v.trim().slice(0, max) : "");
const list = (v: unknown, n: number, max: number) =>
  Array.isArray(v) ? v.map((x) => str(x, max)).filter(Boolean).slice(0, n) : [];

/** Validates shape and screens for dosage/diagnosis advice. Returns null if unsafe. */
export function validateAIOutput(raw: unknown): AIOutput | null {
  if (!raw || typeof raw !== "object") return null;
  const r = raw as Record<string, unknown>;
  const out: AIOutput = {
    title: str(r.title, 120),
    summary: str(r.summary, 2000),
    highlights: list(r.highlights, 6, 300),
    questions_for_clinician: list(r.questions_for_clinician, 5, 300),
    caveats: list(r.caveats, 4, 300),
  };
  if (!out.title || !out.summary) return null;
  const all = [out.title, out.summary, ...out.highlights, ...out.questions_for_clinician].join("\n");
  if (FORBIDDEN.some((re) => re.test(all))) return null;
  if (!out.caveats.some((c) => /not medical advice/i.test(c))) {
    out.caveats.push("Based on self-reported data. This is not medical advice.");
  }
  return out;
}

/**
 * Keeps only numbers, short labels and arrays of those from the statistics, so free-text notes
 * can never be forwarded even if a client sent them.
 */
export function sanitizeStats(input: unknown, depth = 0): unknown {
  if (depth > 5) return null;
  if (typeof input === "number") return Number.isFinite(input) ? Math.round(input * 1000) / 1000 : null;
  if (typeof input === "boolean") return input;
  if (typeof input === "string") return input.slice(0, 80);
  if (Array.isArray(input)) return input.slice(0, 60).map((x) => sanitizeStats(x, depth + 1));
  if (input && typeof input === "object") {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(input).slice(0, 60)) {
      if (/note|text|comment|free/i.test(k)) continue;
      out[k.slice(0, 40)] = sanitizeStats(v, depth + 1);
    }
    return out;
  }
  return null;
}

// ---------------------------------------------------------------------------- OpenAI request

export const OPENAI_URL = "https://api.openai.com/v1/chat/completions";

/**
 * Chat Completions body with strict JSON-schema output. `store: false` asks OpenAI not to keep the
 * completion for later retrieval; only sanitised statistics are ever included.
 */
export function openAIRequestBody(model: string, kind: string, stats: unknown) {
  return {
    model,
    store: false,
    max_completion_tokens: 4000,
    response_format: {
      type: "json_schema",
      json_schema: { name: "pillpack_summary", strict: true, schema: AI_OUTPUT_SCHEMA },
    },
    messages: [
      { role: "system", content: aiSystemPrompt },
      { role: "user", content: `Task: ${kind}\n\nStatistics (JSON, computed on the person's phone):\n${JSON.stringify(stats)}` },
    ],
  };
}

export type OpenAIResult =
  | { ok: true; parsed: unknown; model: string }
  | { ok: false; reason: "refused" | "truncated" | "bad_output" };

/** Reads a Chat Completions response: handles refusals, truncation and invalid JSON. */
export function parseOpenAIResponse(data: unknown): OpenAIResult {
  const d = data as { model?: string; choices?: Array<{ finish_reason?: string; message?: { content?: string | null; refusal?: string | null } }> };
  const choice = d?.choices?.[0];
  if (!choice?.message) return { ok: false, reason: "bad_output" };
  if (choice.message.refusal) return { ok: false, reason: "refused" };
  if (choice.finish_reason === "length") return { ok: false, reason: "truncated" };
  if (choice.finish_reason === "content_filter") return { ok: false, reason: "refused" };
  try {
    return { ok: true, parsed: JSON.parse(choice.message.content ?? ""), model: d.model ?? "" };
  } catch {
    return { ok: false, reason: "bad_output" };
  }
}
