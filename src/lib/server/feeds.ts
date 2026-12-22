import "server-only";
import { lookup as dnsLookup } from "node:dns/promises";
import { BlockList, isIP } from "node:net";
import Papa from "papaparse";
import type { SupabaseClient } from "@supabase/supabase-js";
import { parseResidualCsv, type ResidualRow } from "@/lib/csv";
import { toPeriod } from "@/lib/format";
import { sha256 } from "./crypto";

/**
 * Statements by processor API. One general pull: the owner describes the address, paging and fields on the Connections page,
 * and a new processor needs settings, not code. The rows then go through import_statement like an uploaded file.
 * PROCESSOR_FEED_HOSTS = the host names this server may call, comma separated. The key of each program is in its own variable (feedKeyName).
 */
type Fetcher = typeof fetch;
type Lookup = (host: string) => Promise<{ address: string }[]>;
const FIELDS = { mid: "MID", dba_name: "DBA", volume: "Volume", transactions: "Transactions", amount: "Amount", line_type: "Line type", source_line_id: "Line ID", earned_at: "Earned at", period: "Month" } as const;
export type FeedField = keyof typeof FIELDS;
export type Feed = {
  program_id: string; period: string; run?: string; url: string; auth: "bearer" | "header" | "basic"; auth_header: string | null; body: "json" | "csv"; rows_path: string | null;
  paging: "none" | "cursor" | "page"; page_param: string | null; cursor_path: string | null; period_param: string; period_format: "YYYY-MM" | "YYYYMM" | "YYYY-MM-DD" | "MM/YYYY";
  fields: Partial<Record<FeedField, string>>; amount_unit: "dollars" | "cents";
};
type Row = Record<string, unknown>;
export const LIMITS = { pages: 100, pageBytes: 4 * 1024 * 1024, bytes: 16 * 1024 * 1024, rows: 20_000, fields: 200, pageMs: 10_000 };

/** expired: access refused. limited: too many calls. failed: try again later. held: a person has to look. */
export class FeedError extends Error { constructor(readonly kind: "expired" | "limited" | "failed" | "held", message: string, readonly retryAfter: number | null = null) { super(message); } }
const held = (m: string) => new FeedError("held", m);

export const feedKeyName = (programId: string) => `PROCESSOR_FEED_KEY_${programId.replaceAll("-", "").toUpperCase()}`;
export const feedHosts = () => (process.env.PROCESSOR_FEED_HOSTS ?? "").split(",").map((h) => h.trim().toLowerCase()).filter(Boolean);
/** What is still missing on the server, by name. Never a value. */
export function feedMissing(programId: string, url: string): string[] {
  const host = URL.canParse(url) ? new URL(url).hostname : "";
  return [...(feedHosts().includes(host) ? [] : [`${host} in PROCESSOR_FEED_HOSTS`]), ...(process.env[feedKeyName(programId)] ? [] : [feedKeyName(programId)])];
}

const inside = new BlockList();
for (const [net, bits] of [["0.0.0.0", 8], ["10.0.0.0", 8], ["100.64.0.0", 10], ["127.0.0.0", 8], ["169.254.0.0", 16], ["172.16.0.0", 12], ["192.0.0.0", 24], ["192.168.0.0", 16], ["198.18.0.0", 15], ["224.0.0.0", 3]] as const) inside.addSubnet(net, bits, "ipv4");
/** Only addresses on the public internet. For IPv6 that is 2000::/3, without the ranges that wrap an IPv4 address. */
export function isInternal(ip: string): boolean {
  if (isIP(ip) === 4) return inside.check(ip, "ipv4");
  return !/^[23][0-9a-f]{3}:/i.test(ip) || /^(2002:|2001:0{0,4}:|2001:db8:)/i.test(ip);
}

/** https only, a listed host only, and never an address inside our own network, even when a listed name points there.
 *  The list is the real fence: only names the operator trusts are on it. The look-up catches a listed name that is pointed inside. */
export async function checkAddress(address: string, lookup: Lookup = (h) => dnsLookup(h, { all: true })): Promise<URL> {
  const u = URL.canParse(address) ? new URL(address) : null;
  if (!u || u.protocol !== "https:" || u.port || u.username || u.password || isIP(u.hostname.replace(/^\[|\]$/g, ""))) throw held("The address must be https with a host name, without a port or login.");
  if (!feedHosts().includes(u.hostname)) throw held("This address is not on the server's list of processors.");
  const found = await lookup(u.hostname).catch(() => { throw new FeedError("failed", "The processor's address could not be found."); });
  if (!found.length || found.some((a) => isInternal(a.address))) throw held("The address leads inside our own network. Nothing was sent.");
  return u;
}

const at = (v: unknown, path: string | null | undefined): unknown => (path ?? "").split(".").filter(Boolean).reduce<unknown>((x, k) => (x && typeof x === "object" && Object.hasOwn(x, k) ? (x as Row)[k] : undefined), v);
/** Every field of a row by its full name, so a renamed or new field shows up as another layout. */
function names(row: Row, before = "", depth = 0): string[] {
  return Object.entries(row).flatMap(([k, v]) => (v && typeof v === "object" && !Array.isArray(v) && depth < 4 ? names(v as Row, `${before}${k}.`, depth + 1) : [`${before}${k}`]));
}
const monthAs = (period: string, f: Feed["period_format"]) => { const [y, m] = period.split("-"); return { "YYYY-MM": `${y}-${m}`, YYYYMM: `${y}${m}`, "YYYY-MM-DD": `${y}-${m}-01`, "MM/YYYY": `${m}/${y}` }[f]; };

function retryAfter(r: Response): number | null {
  const h = r.headers.get("retry-after")?.trim();
  if (!h) return null;
  const s = /^\d+$/.test(h) ? Number(h) : Math.ceil((Date.parse(h) - Date.now()) / 1000);
  return Number.isFinite(s) ? Math.min(Math.max(s, 0), 604_800) : null;
}

/** Stops reading at the limit instead of trusting the size the other side gives. */
async function readBody(r: Response, max: number): Promise<{ text: string; size: number }> {
  const parts: Uint8Array[] = []; let size = 0;
  for await (const c of (r.body ?? []) as unknown as AsyncIterable<Uint8Array>) { size += c.length; if (size > max) throw held("The answer is larger than allowed. Nothing was saved."); parts.push(c); }
  return { text: new TextDecoder().decode(Buffer.concat(parts)), size };
}

async function onePage(feed: Feed, u: URL, secret: string, f: Fetcher, ms: number, max: number): Promise<{ rows: Row[]; next: unknown; text: string; size: number }> {
  const key: Record<string, string> = feed.auth === "bearer" ? { Authorization: `Bearer ${secret}` } : feed.auth === "basic" ? { Authorization: `Basic ${Buffer.from(secret).toString("base64")}` } : { [feed.auth_header ?? ""]: secret };
  let r: Response, text: string, size: number;
  try {
    r = await f(u.toString(), { method: "GET", redirect: "error", cache: "no-store", signal: AbortSignal.timeout(ms), headers: { Accept: feed.body === "csv" ? "text/csv" : "application/json", ...key } });
    if (r.ok) ({ text, size } = await readBody(r, max)); else { void r.body?.cancel().catch(() => {}); text = ""; size = 0; }
  } catch (x) { if (x instanceof FeedError) throw x; throw new FeedError("failed", "The processor did not answer in time, or sent us to another address."); }
  if (r.status === 401 || r.status === 403) throw new FeedError("expired", `The processor refused our access (${r.status}).`);
  if (r.status === 429) throw new FeedError("limited", "The processor asked us to slow down (429).", retryAfter(r));
  if (r.status === 408 || r.status >= 500) throw new FeedError("failed", `The processor answered with an error (${r.status}).`, retryAfter(r));
  if (r.status !== 200) throw held(`The processor did not accept the request (${r.status}). Check the address and settings.`);
  if (feed.body === "csv") {
    const p = Papa.parse<Row>(text.replace(/^\uFEFF/, "").trim(), { header: true, skipEmptyLines: "greedy", transformHeader: (h) => h.trim() });
    if (p.errors.some((e) => e.code !== "UndetectableDelimiter")) throw held("The answer is not a readable CSV file.");
    return { rows: p.data, next: null, text, size };
  }
  let j: unknown;
  try { j = JSON.parse(text); } catch { throw held("The answer is not readable JSON."); }
  const rows = at(j, feed.rows_path);
  if (!Array.isArray(rows) || rows.some((x) => !x || typeof x !== "object" || Array.isArray(x))) throw held("The list of rows is not where the settings say. The processor may have changed its answer.");
  return { rows: rows as Row[], next: feed.cursor_path ? at(j, feed.cursor_path) : null, text, size };
}

type Options = { f?: Fetcher; lookup?: Lookup; ms?: number; pages?: number };
/** Reads every page or fails as a whole. */
export async function pull(feed: Feed, o: Options = {}): Promise<{ rows: Row[]; more: boolean }> {
  const base = await checkAddress(feed.url, o.lookup), secret = process.env[feedKeyName(feed.program_id)], end = Date.now() + (o.ms ?? 45_000);
  if (!secret) throw held("The key for this program is missing on the server.");
  base.searchParams.set(feed.period_param, monthAs(feed.period, feed.period_format));
  const rows: Row[] = [], seen = new Set<string>(); let bytes = 0, cursor: string | null = null;
  for (let n = 1; ; n++) {
    const left = end - Date.now();
    if (left <= 0) throw new FeedError("failed", "The pull took too long. Nothing was saved.");
    const u = new URL(base);
    if (feed.paging === "page") u.searchParams.set(feed.page_param!, String(n));
    if (cursor !== null) u.searchParams.set(feed.page_param!, cursor);
    const p = await onePage(feed, u, secret, o.f ?? fetch, Math.min(LIMITS.pageMs, left), Math.min(LIMITS.pageBytes, LIMITS.bytes - bytes));
    bytes += p.size; for (const r of p.rows) rows.push(r);
    if (rows.length > LIMITS.rows) throw held(`More than ${LIMITS.rows.toLocaleString("en-US")} rows. Nothing was saved.`);
    if (feed.paging === "none" || (feed.paging === "page" && !p.rows.length)) return { rows, more: false };
    // The same page or mark twice means the paging does not work; going on would count rows double.
    const mark = feed.paging === "page" ? sha256(p.text) : String(p.next ?? "");
    if (feed.paging === "cursor") {
      if (p.next === null || p.next === undefined || p.next === "" || p.next === false) return { rows, more: false };
      if (typeof p.next !== "string" && !Number.isSafeInteger(p.next)) throw held("The mark for the next page cannot be read.");
      cursor = mark;
    }
    if (seen.has(mark)) throw held("The processor sent the same page twice. Check the paging settings. Nothing was saved.");
    seen.add(mark);
    if (n >= (o.pages ?? Infinity)) return { rows, more: true };
    if (n >= LIMITS.pages) throw held(`More than ${LIMITS.pages} pages. Nothing was saved.`);
  }
}

export type Staged = { headers: string[]; rows: ResidualRow[]; sha256: string; original: string };
/** Turns the answer into the same rows a file gives. One row that cannot be read holds the whole pull. */
export function toStatement(feed: Feed, raw: Row[]): Staged {
  if (!raw.length) return { headers: [], rows: [], sha256: "", original: "" };
  const headers = [...new Set(raw.flatMap((r) => names(r)))].sort();
  if (headers.length > LIMITS.fields || headers.some((h) => h.length > 120)) throw held("The rows have too many different fields. Check where the list of rows is.");
  const used = (Object.keys(FIELDS) as FeedField[]).filter((k) => feed.fields[k]);
  // A CSV column may have a dot in its name; a JSON field is found by its path.
  const read = (r: Row, k: FeedField) => (feed.body === "csv" ? r[feed.fields[k]!] : at(r, feed.fields[k]));
  const gone = used.filter((k) => raw.every((r) => read(r, k) === undefined));
  if (gone.length) throw held(`Not in the answer any more: ${gone.map((k) => `${feed.fields[k]} (${FIELDS[k]})`).join(", ")}. The processor changed its fields. Nothing was saved.`);
  const bad: string[] = [], ids = new Set<string>();
  const cells = raw.map((r, i) => used.map((k) => {
    const v = read(r, k), s = v === null || v === undefined ? "" : String(v).trim(), say = (why: string) => { bad.push(`row ${i + 1}: ${why}`); return ""; };
    if (v && typeof v === "object") return say(`${FIELDS[k]} is not a single value`);
    // A long number loses its last digits when it is not sent as text.
    if ((k === "mid" || k === "source_line_id") && typeof v === "number" && !Number.isSafeInteger(v)) return say(`${FIELDS[k]} is a number too long to read exactly`);
    if (k === "mid" && !s) return say("no MID");
    if (k === "source_line_id" && s) { if (ids.has(s)) return say("a line ID that was already used"); ids.add(s); }
    if (k === "period" && s && toPeriod(s) !== feed.period) return say("another month, or one that cannot be read");
    return s;
  }));
  const title = (k: FeedField) => (k === "amount" && feed.amount_unit === "cents" ? "Amount cents" : FIELDS[k]);
  const original = Papa.unparse({ fields: used.map(title), data: cells }, { newline: "\n" }) + "\n";
  const parsed = parseResidualCsv(original);
  for (const p of parsed.problems) if (!p.message.startsWith("Missing MID")) bad.push(`row ${p.row - 1}: the amount cannot be read`);
  if (bad.length || parsed.rows.length !== raw.length) throw held(`${bad.length || "Some"} value(s) cannot be read (${bad.slice(0, 3).join("; ")}). Nothing was saved.`);
  // The month and program are part of the fingerprint: two months may honestly hold the same rows. The order of the rows is not.
  const [head, ...lines] = cells.length ? [used.join(), ...cells.map((c) => JSON.stringify(c)).sort()] : [""];
  return { headers, rows: parsed.rows, original, sha256: sha256([feed.program_id, feed.period, feed.amount_unit, head, ...lines].join("\n")) };
}

/** One started run: read, turn into rows, hand over. The database closes the run once, whatever happened. */
export async function runFeed(admin: SupabaseClient, feed: Feed & { run: string }, o: Options = {}): Promise<{ outcome: string; message: string; import_id: string | null }> {
  let result: Record<string, unknown>;
  try {
    const s = toStatement(feed, (await pull(feed, o)).rows);
    result = { outcome: "rows", headers: s.headers, rows: s.rows, ...(s.rows.length ? { sha256: s.sha256 } : {}), ...(s.original.length <= 2_000_000 ? { original: s.original } : {}) };
  } catch (x) {
    // Only our own words are kept: another error could repeat the request with its key.
    result = x instanceof FeedError ? { outcome: x.kind, message: x.message, retry_after: x.retryAfter } : { outcome: "failed", message: "The pull failed on our side. Nothing was saved." };
  }
  const { data, error } = await admin.rpc("feed_settle", { p_run: feed.run, p: result });
  if (error) throw new Error(error.message);
  return data as { outcome: string; message: string; import_id: string | null };
}

/** The scheduled part: as many waiting feeds as fit in the time. A processor that is down has its own alert and does not fail the job. */
export async function syncFeeds(admin: SupabaseClient, o: Options = {}) {
  if (!feedHosts().length) return { skipped: "not configured" };
  const end = Date.now() + (o.ms ?? 12_000), out: Record<string, number> = {};
  while (end - Date.now() > 4_000) {
    const { data, error } = await admin.rpc("feed_claim");
    if (error) throw new Error(error.message);
    if (!data) break;
    const r = await runFeed(admin, data as Feed & { run: string }, { ...o, ms: end - Date.now() });
    out[r.outcome] = (out[r.outcome] ?? 0) + 1;
  }
  return out;
}

/** Reads one page and saves nothing. Only names and counts come back, no values. */
export async function testFeed(feed: Feed, o: Options = {}): Promise<string> {
  const { rows, more } = await pull(feed, { ...o, pages: 1 });
  if (!rows.length) return `The processor answered, without rows for ${feed.period.slice(0, 7)}. Nothing was saved.`;
  const s = toStatement(feed, rows);
  return `The processor answered with ${rows.length} readable row(s)${more ? " on the first page" : ""}. Fields: ${s.headers.join(", ")}. Nothing was saved.`;
}
