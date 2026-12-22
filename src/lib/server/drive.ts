import "server-only";
import { createSign } from "node:crypto";
import type { SupabaseClient } from "@supabase/supabase-js";

/**
 * Reads the company's Google Sheet with a service account that has viewer access to that one file. Read-only by scope:
 * the CRM never writes to the workbook. GOOGLE_SHEETS_KEY = the service account's JSON key, on the server only.
 */
type Fetcher = typeof fetch;
type Key = { client_email: string; private_key: string };
const key = (): Key | null => { try { const k = JSON.parse(process.env.GOOGLE_SHEETS_KEY ?? "") as Key; return k.client_email && k.private_key ? k : null; } catch { return null; } };
export const sheetsReady = () => Boolean(key());

async function token(f: Fetcher): Promise<string> {
  const k = key(); if (!k) throw new Error("The Google key is missing on the server.");
  const b64 = (v: object) => Buffer.from(JSON.stringify(v)).toString("base64url"), now = Math.floor(Date.now() / 1000);
  const body = `${b64({ alg: "RS256", typ: "JWT" })}.${b64({ iss: k.client_email, scope: "https://www.googleapis.com/auth/spreadsheets.readonly", aud: "https://oauth2.googleapis.com/token", iat: now, exp: now + 3600 })}`;
  const r = await f("https://oauth2.googleapis.com/token", { method: "POST", signal: AbortSignal.timeout(10_000), headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: `${body}.${createSign("RSA-SHA256").update(body).sign(k.private_key).toString("base64url")}` }) });
  if (!r.ok) throw new Error(`Google refused the sign-in (${r.status}).`);
  return ((await r.json()) as { access_token: string }).access_token;
}

export function toRows(values: unknown[][], needed: string[]): Record<string, string>[] {
  const head = (values[0] ?? []).map((h) => String(h ?? "").trim());
  const missing = needed.filter((c) => !head.includes(c)), twice = needed.filter((c) => head.indexOf(c) !== head.lastIndexOf(c));
  if (missing.length) throw new Error(`Missing column: ${missing.join(", ")}`);
  if (twice.length) throw new Error(`This column appears twice: ${twice.join(", ")}`);
  // Only the approved columns leave this function.
  return values.slice(1).map((r) => Object.fromEntries(needed.map((c) => [c, String(r[head.indexOf(c)] ?? "").trim()])));
}

type Source = { id: string; file_ref: string; tab: string; key_column: string; columns: string[] };
export async function refreshSheet(admin: SupabaseClient, s: Source, f: Fetcher = fetch) {
  let rows: Record<string, string>[] | null = null, problem: string | null = null;
  try {
    const t = await token(f);
    const r = await f(`https://sheets.googleapis.com/v4/spreadsheets/${encodeURIComponent(s.file_ref)}/values/${encodeURIComponent(s.tab)}?majorDimension=ROWS`, { headers: { Authorization: `Bearer ${t}` }, redirect: "error", cache: "no-store", signal: AbortSignal.timeout(20_000) });
    if (!r.ok) throw new Error(r.status === 403 || r.status === 404 ? "The workbook is not shared with the CRM, or it was moved." : `Google answered ${r.status}.`);
    rows = toRows(((await r.json()) as { values?: unknown[][] }).values ?? [], [...new Set([s.key_column, ...s.columns])]);
    if (!rows.length) throw new Error("The sheet is empty. Nothing was changed.");
    if (rows.length > 20_000) throw new Error("The sheet has more than 20,000 rows.");
  } catch (x) { problem = x instanceof Error ? x.message : "failed"; }
  const { data, error } = await admin.rpc("stage_sheet", { p_source: s.id, p_rows: rows, p_error: problem });
  if (error) throw new Error(error.message);
  return { ...(data as object), problem };
}

export async function syncSheets(admin: SupabaseClient, f: Fetcher = fetch) {
  const { data } = await admin.from("sheet_sources").select("*").eq("enabled", true);
  let done = 0; const bad: string[] = [];
  for (const s of data ?? []) {
    // After a failure it is tried hourly, not every five minutes.
    const wait = (s.last_error ? 1 : s.every_hours) * 3_600_000 - 120_000;
    if (s.last_try_at && Date.now() - Date.parse(s.last_try_at) < wait) continue;
    const r = await refreshSheet(admin, s, f); if (r.problem) bad.push(`${s.name}: ${r.problem}`); else done++;
  }
  if (bad.length) throw new Error(bad[0]);
  return { refreshed: done };
}
