import "server-only";
import { redact } from "@/lib/redact";

/**
 * Optional processor lookup. PROCESSOR_LOOKUPS is a JSON object kept on the server:
 *   { "<program id>": { "url": "https://api.example.com/v1/merchants/{mid}/status", "header": "Authorization", "secret_env": "ACME_API_KEY", "fields": ["status","last_batch_date"] } }
 * Only GET is ever used, only over https, and only the listed fields are kept.
 */
type Conf = { url: string; header?: string; secret_env?: string; fields: string[] };
function conf(programId: string): Conf | null {
  try {
    const c = (JSON.parse(process.env.PROCESSOR_LOOKUPS ?? "{}") as Record<string, Conf>)[programId];
    return c?.url?.startsWith("https://") && c.url.includes("{mid}") && Array.isArray(c.fields) && c.fields.length ? c : null;
  } catch { return null; }
}
export const lookupReady = (programId: string | null | undefined) => Boolean(programId && conf(programId));

export async function processorLookup(programId: string, mid: string): Promise<Record<string, string | number | boolean>> {
  const c = conf(programId);
  if (!c) throw new Error("No lookup is configured for this program.");
  const secret = c.secret_env ? process.env[c.secret_env] : undefined;
  if (c.secret_env && !secret) throw new Error("The processor key is missing on the server.");
  const r = await fetch(c.url.replace("{mid}", encodeURIComponent(mid)), { method: "GET", redirect: "error", cache: "no-store", signal: AbortSignal.timeout(10_000), headers: { Accept: "application/json", ...(secret ? { [c.header ?? "Authorization"]: secret } : {}) } });
  if (!r.ok) throw new Error(`The processor answered ${r.status}.`);
  const j = (await r.json()) as Record<string, unknown>;
  const out: Record<string, string | number | boolean> = {};
  for (const f of c.fields) { const v = j[f]; if (typeof v === "number" || typeof v === "boolean") out[f] = v; else if (typeof v === "string") out[f] = redact(v).slice(0, 300); }
  return out;
}
