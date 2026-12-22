import "server-only";
import { createHash } from "node:crypto";
import { newToken, sha256, vaultReady } from "./crypto";

/**
 * Google Calendar and Microsoft 365 behind one small interface. Both are optional: without their variables nothing is offered.
 *   Google      GOOGLE_CALENDAR_CLIENT_ID, GOOGLE_CALENDAR_CLIENT_SECRET
 *   Microsoft   MS_CALENDAR_CLIENT_ID, MS_CALENDAR_CLIENT_SECRET, MS_CALENDAR_TENANT_ID
 * The CRM makes its own calendar in the person's account and reads only that one, so the person's other events never pass through here.
 */
type Fetcher = typeof fetch;
export type Provider = "google" | "microsoft";
export const PROVIDERS = [["google", "Google"], ["microsoft", "Microsoft 365"]] as const;
export type Entry = { title: string; location: string | null; link: string | null; starts: string; ends: string; all_day: boolean; tz: string; kind: string };
export type Remote = { event_id: string; etag: string | null; deleted: boolean; starts?: string; ends?: string; all_day?: boolean; uid?: string };
export type Page = { events: Remote[]; cursor: string; more: boolean };
export interface CalendarApi {
  makeCalendar(): Promise<string>;
  /** Changes since the cursor; without a cursor everything. */
  changes(calendar: string, cursor: string | null, windowEnd: Date): Promise<Page>;
  get(calendar: string, id: string): Promise<Remote | null>;
  /** Looks for our own event after an unclear answer. */
  find(calendar: string, marker: string): Promise<Remote | null>;
  create(calendar: string, marker: string, e: Entry): Promise<Remote>;
  /** Refused with "changed" when the event is not the version we know. */
  update(calendar: string, id: string, etag: string | null, e: Entry, times: boolean): Promise<Remote>;
  remove(calendar: string, id: string): Promise<void>;
}
type Kind = "revoked" | "limit" | "unclear" | "gone" | "changed" | "exists" | "stale" | "refused";
export class CalendarError extends Error { constructor(message: string, readonly kind: Kind, readonly wait = 0) { super(message); } }

const NAME = "Merchant Bloom CRM", ZONE = "America/New_York", TIMEOUT = 5_000;
const env = (n: string) => process.env[n] ?? "";
const CONFIG = {
  google: { name: "Google", id: () => env("GOOGLE_CALENDAR_CLIENT_ID"), secret: () => env("GOOGLE_CALENDAR_CLIENT_SECRET"), login: () => "https://accounts.google.com/o/oauth2/v2/auth", token: () => "https://oauth2.googleapis.com/token",
    // Only calendars this app made itself.
    need: "https://www.googleapis.com/auth/calendar.app.created", scope: "openid email https://www.googleapis.com/auth/calendar.app.created", extra: { access_type: "offline", prompt: "consent" } },
  microsoft: { name: "Microsoft", id: () => env("MS_CALENDAR_CLIENT_ID"), secret: () => env("MS_CALENDAR_CLIENT_SECRET"), login: () => `https://login.microsoftonline.com/${tenant()}/oauth2/v2.0/authorize`, token: () => `https://login.microsoftonline.com/${tenant()}/oauth2/v2.0/token`,
    need: "Calendars.ReadWrite", scope: "openid email offline_access https://graph.microsoft.com/Calendars.ReadWrite", extra: { prompt: "select_account" } },
} as const;
const tenant = () => { const t = env("MS_CALENDAR_TENANT_ID"); return /^[\w.-]{1,100}$/.test(t) ? t : ""; };
export const calendarReady = (p: Provider) => Boolean(CONFIG[p].id() && CONFIG[p].secret() && (p === "google" || tenant()) && vaultReady());
export const anyCalendarReady = () => PROVIDERS.some(([p]) => calendarReady(p));

// ---------------------------------------------------------------- signing in
export function authorizeUrl(p: Provider, redirectUri: string, state: string, verifier: string) {
  const c = CONFIG[p];
  return `${c.login()}?${new URLSearchParams({ client_id: c.id(), redirect_uri: redirectUri, response_type: "code", scope: c.scope, state, code_challenge: createHash("sha256").update(verifier).digest("base64url"), code_challenge_method: "S256", ...c.extra })}`;
}
export const newVerifier = newToken;

type Tokens = { access_token: string; refresh_token?: string; scope?: string; id_token?: string };
async function tokens(p: Provider, body: Record<string, string>, f: Fetcher): Promise<Tokens> {
  const c = CONFIG[p];
  let r: Response;
  try { r = await f(c.token(), { method: "POST", redirect: "error", cache: "no-store", signal: AbortSignal.timeout(TIMEOUT), headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams({ client_id: c.id(), client_secret: c.secret(), ...body }) }); }
  catch { throw new CalendarError(`${c.name} sign-in did not answer.`, "unclear"); }
  if (r.ok) return (await r.json()) as Tokens;
  const code = ((await r.json().catch(() => ({}))) as { error?: string }).error;
  // Only this answer means the person's access ended. A wrong key on our side must not cost anybody their connection.
  if (code === "invalid_grant") throw new CalendarError(`${c.name} no longer lets the CRM in.`, "revoked");
  throw new CalendarError(`${c.name} refused the sign-in (${r.status}).`, r.status === 429 ? "limit" : "refused", retryAfter(r));
}
export async function exchangeCode(p: Provider, code: string, verifier: string, redirectUri: string, f: Fetcher = fetch) {
  const t = await tokens(p, { grant_type: "authorization_code", code, code_verifier: verifier, redirect_uri: redirectUri }, f);
  if (!t.refresh_token || !(t.scope ?? "").split(" ").some((s) => s === CONFIG[p].need || s.endsWith(`/${CONFIG[p].need}`))) throw new CalendarError("The calendar permission was not given.", "refused");
  // Straight from the sign-in service over TLS, so the signature adds nothing here.
  const who = JSON.parse(Buffer.from((t.id_token ?? "").split(".")[1] ?? "", "base64url").toString("utf8") || "{}") as { sub?: string; email?: string };
  if (!who.sub) throw new CalendarError("The account could not be recognised.", "refused");
  return { refresh: t.refresh_token, account: sha256(`${p}|${who.sub}`), email: who.email?.slice(0, 200) ?? null };
}
export const refreshAccess = (p: Provider, refresh: string, f: Fetcher = fetch) => tokens(p, { grant_type: "refresh_token", refresh_token: refresh }, f);
/** Best effort: Google also forgets the permission. Microsoft has no such call; the person can remove the app in their account. */
export async function revokeAccess(p: Provider, refresh: string, f: Fetcher = fetch) {
  if (p === "google") await f("https://oauth2.googleapis.com/revoke", { method: "POST", redirect: "error", signal: AbortSignal.timeout(TIMEOUT), body: new URLSearchParams({ token: refresh }) }).catch(() => undefined);
}

// ---------------------------------------------------------------- calls
const retryAfter = (r: Response) => { const v = r.headers.get("retry-after"); if (!v) return 0; const s = Number(v); return Math.min(86_400, Math.max(0, Number.isFinite(s) ? s : Math.ceil((Date.parse(v) - Date.now()) / 1000) || 0)); };
const LIMITS = /rateLimitExceeded|quotaExceeded|TooManyRequests|ApplicationThrottled/i;
function caller(name: string, base: string, access: string, f: Fetcher, extra: Record<string, string> = {}) {
  return async <T>(path: string, init: RequestInit = {}): Promise<T> => {
    const url = path.startsWith("https://") ? path : `${base}${path}`;
    if (!url.startsWith(`${base}/`)) throw new CalendarError("Unexpected calendar address.", "stale");
    let r: Response, text: string;
    try {
      r = await f(url, { ...init, redirect: "error", cache: "no-store", signal: AbortSignal.timeout(TIMEOUT), headers: { Authorization: `Bearer ${access}`, "Content-Type": "application/json", ...extra, ...init.headers } });
      text = await r.text();
    } catch { throw new CalendarError(`${name} did not answer.`, "unclear"); }
    if (r.ok) return (text ? JSON.parse(text) : {}) as T;
    // Whether access ended is decided by the next sign-in, never by one refused call.
    const kind: Kind = r.status === 429 || (r.status === 403 && LIMITS.test(text)) ? "limit" : r.status >= 500 || r.status === 408 || r.status === 401 ? "unclear" : r.status === 404 ? "gone" : r.status === 410 ? "stale" : r.status === 412 ? "changed" : r.status === 409 ? "exists"
      : /syncState|resyncRequired|fullSyncRequired/i.test(text) ? "stale" : "refused";
    throw new CalendarError(`${name} answered ${r.status}.`, kind, retryAfter(r));
  };
}
const orNull = async <T>(p: Promise<T>) => { try { return await p; } catch (e) { if (e instanceof CalendarError && ["gone", "stale"].includes(e.kind)) return null; throw e; } };
const iso = (v: string) => new Date(v).toISOString(), day = (v: string) => iso(v).slice(0, 10), midnight = (v: string) => `${v.slice(0, 10)}T00:00:00.000Z`;
const seg = encodeURIComponent;

// ---------------------------------------------------------------- Google
type GTime = { date?: string; dateTime?: string };
type GEvent = { id: string; status?: string; etag?: string; iCalUID?: string; start?: GTime; end?: GTime };
const G_FIELDS = "id,status,etag,iCalUID,start,end";
const fromGoogle = (e: GEvent): Remote => e.status === "cancelled" || !e.start || !e.end ? { event_id: e.id, etag: e.etag ?? null, deleted: true }
  : { event_id: e.id, etag: e.etag ?? null, deleted: false, uid: e.iCalUID, all_day: Boolean(e.start.date), starts: e.start.date ? midnight(e.start.date) : iso(e.start.dateTime!), ends: e.end.date ? midnight(e.end.date) : iso(e.end.dateTime!) };
// The other form is cleared, because an event can change between a whole day and an hour.
const googleBody = (e: Entry, times: boolean) => ({
  summary: e.title, location: e.location ?? "", description: e.link ? `Open in the CRM: ${e.link}` : "", ...(times ? {
    start: e.all_day ? { date: day(e.starts), dateTime: null, timeZone: null } : { date: null, dateTime: iso(e.starts), timeZone: e.tz }, end: e.all_day ? { date: day(e.ends), dateTime: null, timeZone: null } : { date: null, dateTime: iso(e.ends), timeZone: e.tz },
    transparency: e.kind === "task" ? "transparent" : "opaque" } : {}) });
function google(access: string, f: Fetcher): CalendarApi {
  const call = caller("Google", "https://www.googleapis.com/calendar/v3", access, f), at = (c: string, id = "") => `/calendars/${seg(c)}/events${id && `/${seg(id)}`}`;
  const get = async (c: string, id: string) => { const e = await orNull(call<GEvent>(`${at(c, id)}?fields=${G_FIELDS}`)); return e && fromGoogle(e); };
  return {
    async makeCalendar() { return (await call<{ id: string }>("/calendars", { method: "POST", body: JSON.stringify({ summary: NAME, timeZone: ZONE }) })).id; },
    async changes(c, cursor) {
      const q = new URLSearchParams({ maxResults: "250", fields: `nextPageToken,nextSyncToken,items(${G_FIELDS})` });
      for (const [k, v] of new URLSearchParams(cursor ?? "")) q.set(k, v);
      const r = await call<{ items?: GEvent[]; nextPageToken?: string; nextSyncToken?: string }>(`${at(c)}?${q}`), sync = new URLSearchParams(cursor ?? "").get("syncToken");
      return { events: (r.items ?? []).map(fromGoogle), more: Boolean(r.nextPageToken), cursor: new URLSearchParams(r.nextPageToken ? { ...(sync ? { syncToken: sync } : {}), pageToken: r.nextPageToken } : { syncToken: r.nextSyncToken ?? "" }).toString() };
    },
    get, find: get,   // our marker is the event's own id
    async create(c, marker, e) { return fromGoogle(await call<GEvent>(`${at(c)}?sendUpdates=none&fields=${G_FIELDS}`, { method: "POST", body: JSON.stringify({ id: marker, ...googleBody(e, true) }) })); },
    async update(c, id, etag, e, times) { return fromGoogle(await call<GEvent>(`${at(c, id)}?sendUpdates=none&fields=${G_FIELDS}`, { method: "PATCH", headers: etag ? { "If-Match": etag } : {}, body: JSON.stringify(googleBody(e, times)) })); },
    async remove(c, id) { await orNull(call(`${at(c, id)}?sendUpdates=none`, { method: "DELETE" })); },
  };
}

// ---------------------------------------------------------------- Microsoft
type MEvent = { id: string; "@odata.etag"?: string; "@removed"?: object; isCancelled?: boolean; iCalUId?: string; isAllDay?: boolean; start?: { dateTime: string }; end?: { dateTime: string } };
const M_FIELDS = "$select=id,iCalUId,isAllDay,isCancelled,start,end", M_PROP = "String {6f1d2b0c-7a53-4c1e-9a7e-2d0b6c1f4e58} Name MerchantBloom";
const utc = (v: string) => iso(/Z$|[+-]\d\d:\d\d$/.test(v) ? v : `${v.slice(0, 23)}Z`);
const fromMicrosoft = (e: MEvent): Remote => e["@removed"] || !e.start || !e.end ? { event_id: e.id, etag: null, deleted: true }
  : { event_id: e.id, etag: e["@odata.etag"] ?? null, deleted: false, uid: e.iCalUId, all_day: Boolean(e.isAllDay), starts: e.isAllDay ? midnight(e.start.dateTime) : utc(e.start.dateTime), ends: e.isAllDay ? midnight(e.end.dateTime) : utc(e.end.dateTime) };
const microsoftBody = (e: Entry, times: boolean) => {
  const t = (v: string) => (e.all_day ? { dateTime: `${day(v)}T00:00:00`, timeZone: e.tz } : { dateTime: iso(v).slice(0, 19), timeZone: "UTC" });
  return { subject: e.title, location: { displayName: e.location ?? "" }, body: { contentType: "text", content: e.link ? `Open in the CRM: ${e.link}` : "" }, ...(times ? { isAllDay: e.all_day, start: t(e.starts), end: t(e.ends), showAs: e.kind === "task" ? "free" : "busy" } : {}) };
};
function microsoft(access: string, f: Fetcher): CalendarApi {
  const call = caller("Microsoft", "https://graph.microsoft.com/v1.0", access, f, { Prefer: 'IdType="ImmutableId", outlook.timezone="UTC", odata.maxpagesize=50' });
  const byName = async () => (await call<{ value: { id: string; name: string }[] }>("/me/calendars?$select=id,name&$top=100")).value.find((c) => c.name === NAME)?.id;
  return {
    // Found by name first, so an unclear answer does not leave two.
    async makeCalendar() { return (await byName()) ?? (await call<{ id: string }>("/me/calendars", { method: "POST", body: JSON.stringify({ name: NAME }) })).id; },
    async changes(c, cursor, windowEnd) {
      const r = await call<{ value: MEvent[]; "@odata.nextLink"?: string; "@odata.deltaLink"?: string }>(cursor ?? `/me/calendars/${seg(c)}/calendarView/delta?startDateTime=${new Date(Date.now() - 30 * 86_400_000).toISOString()}&endDateTime=${windowEnd.toISOString()}`);
      const next = r["@odata.nextLink"], cursorOut = next ?? r["@odata.deltaLink"];
      if (!cursorOut) throw new CalendarError("Microsoft sent an incomplete answer.", "unclear");
      return { events: r.value.map(fromMicrosoft), more: Boolean(next), cursor: cursorOut };
    },
    async get(c, id) { const e = await orNull(call<MEvent>(`/me/calendars/${seg(c)}/events/${seg(id)}?${M_FIELDS}`)); return e && fromMicrosoft(e); },
    async find(c, marker) { const e = (await call<{ value: MEvent[] }>(`/me/calendars/${seg(c)}/events?${M_FIELDS}&$top=1&$filter=${seg(`singleValueExtendedProperties/Any(ep: ep/id eq '${M_PROP}' and ep/value eq '${marker}')`)}`)).value[0]; return e ? fromMicrosoft(e) : null; },
    async create(c, marker, e) {
      const h = sha256(marker), transactionId = `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20, 32)}`;
      return fromMicrosoft(await call<MEvent>(`/me/calendars/${seg(c)}/events`, { method: "POST", body: JSON.stringify({ transactionId, singleValueExtendedProperties: [{ id: M_PROP, value: marker }], ...microsoftBody(e, true) }) }));
    },
    async update(c, id, etag, e, times) { return fromMicrosoft(await call<MEvent>(`/me/calendars/${seg(c)}/events/${seg(id)}`, { method: "PATCH", headers: etag ? { "If-Match": etag } : {}, body: JSON.stringify(microsoftBody(e, times)) })); },
    async remove(c, id) { await orNull(call(`/me/calendars/${seg(c)}/events/${seg(id)}`, { method: "DELETE" })); },
  };
}
export const calendarApi = (p: Provider, access: string, f: Fetcher = fetch): CalendarApi => (p === "google" ? google : microsoft)(access, f);
