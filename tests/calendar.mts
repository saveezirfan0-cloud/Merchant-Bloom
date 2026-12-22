/**
 * Two-way calendar sync [V04, V25] against a pretend Google and a pretend Microsoft, held in memory. No network.  npm run test:calendar
 * The second half needs the test database: run tests/db/run.sh first, then set TEST_DB (and PGHOST, PGUSER) to the same values. Without TEST_DB it is skipped.
 */
import { createHash, randomBytes, randomUUID } from "node:crypto";
import { spawnSync } from "node:child_process";
Object.assign(process.env, { VAULT_ENCRYPTION_KEY: randomBytes(32).toString("base64"), GOOGLE_CALENDAR_CLIENT_ID: "g-id", GOOGLE_CALENDAR_CLIENT_SECRET: "g-secret", MS_CALENDAR_CLIENT_ID: "m-id", MS_CALENDAR_CLIENT_SECRET: "m-secret", MS_CALENDAR_TENANT_ID: "tenant-1", NEXT_PUBLIC_SITE_URL: "https://crm.example.com" });
const { authorizeUrl, calendarApi, calendarReady, exchangeCode, refreshAccess, CalendarError } = await import("../src/lib/server/calendar");
const { syncCalendars } = await import("../src/lib/server/calendar-sync");
const { encryptBlob } = await import("../src/lib/server/crypto");
type Provider = "google" | "microsoft";

let failures = 0;
const check = (ok: boolean, msg: string, seen?: unknown) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok ? "" : ` (${JSON.stringify(seen)})`}`); if (!ok) failures++; };

// ---------------------------------------------------------------- the pretend service: one account, two dialects
type Ev = { id: string; cal: string; title: string; place: string; text: string; start: string; end: string; day: boolean; marker: string; v: number; at: number; gone: boolean };
type Fault = { when: (method: string, path: string) => boolean; how: "down" | "lost" | number; times: number; wait?: string; before?: () => void };
class Service {
  events = new Map<string, Ev>(); calendars = new Set<string>(); clock = 1; oldest = 0; calls: string[] = []; faults: Fault[] = []; revoked = false; refresh = "refresh-1"; pageSize = 3;
  constructor(readonly p: Provider) {}
  live() { return [...this.events.values()].filter((e) => !e.gone); }
  named(t: string) { return this.live().filter((e) => e.title === t); }
  touch(e: Ev, c: Partial<Ev>) { Object.assign(e, c, { v: e.v + 1, at: ++this.clock }); }
  etag = (e: Ev) => `"${e.v}"`;
  writes() { return this.calls.filter((c) => /^(POST|PATCH|DELETE) .*\/events/.test(c)).length; }
  fetch = (async (input: string | URL, init: RequestInit = {}) => {
    const u = new URL(String(input)), method = init.method ?? "GET", path = decodeURIComponent(u.pathname) + decodeURIComponent(u.search);
    if (init.redirect !== "error" || !init.signal) throw new Error("test: a call without redirect or timeout protection");
    this.calls.push(`${method} ${u.host}${path}`);
    const f = this.faults.find((x) => x.times > 0 && x.when(method, path));
    if (f) { f.times--; f.before?.(); if (f.how === "down") throw new Error("network"); if (typeof f.how === "number" && f.how) return this.say(f.how, { error: "pretend" }, f.wait ? { "retry-after": f.wait } : {}); }
    const r = this.answer(method, u, init); if (f?.how === "lost") throw new Error("answer lost"); return r;
  }) as typeof fetch;
  say = (status: number, body: unknown, headers: Record<string, string> = {}) => new Response(status === 204 ? null : JSON.stringify(body), { status, headers });
  answer(method: string, u: URL, init: RequestInit): Response {
    if (/\/token$/.test(u.pathname)) {
      if (this.revoked) return this.say(400, { error: "invalid_grant" });
      const b = init.body as URLSearchParams; if (b.get("grant_type") === "refresh_token" && b.get("refresh_token") !== this.refresh) return this.say(400, { error: "invalid_grant" });
      if (this.p === "microsoft") this.refresh = `refresh-${++this.clock}`;   // Microsoft hands out a new one each time
      return this.say(200, { access_token: "access", ...(this.p === "microsoft" ? { refresh_token: this.refresh } : {}) });
    }
    if (new Headers(init.headers).get("authorization") !== "Bearer access") return this.say(401, {});
    const body = init.body ? JSON.parse(String(init.body)) : {}, match = new Headers(init.headers).get("if-match"), parts = decodeURIComponent(u.pathname).split("/"), at = parts.indexOf("calendars");
    const cal = parts[at + 1], what = parts[at + 2], id = parts[at + 3], g = this.p === "google", show = g ? this.google : this.microsoft;
    if (!cal) { if (method === "GET") return this.say(200, { value: [...this.calendars].map((c) => ({ id: c, name: "Merchant Bloom CRM" })) }); const c = `cal-${this.calendars.size + 1}`; this.calendars.add(c); return this.say(200, { id: c }); }
    if (!this.calendars.has(cal)) return this.say(404, {});
    if (what === "calendarView" || (what === "events" && !id && method === "GET" && !u.searchParams.has("$filter"))) return this.list(u, cal, show);
    if (what === "events" && !id && method === "GET") { const e = this.live().find((x) => u.searchParams.get("$filter")!.includes(`'${x.marker}'`)); return this.say(200, { value: e ? [this.microsoft(e)] : [] }); }
    if (method === "POST") {
      const marker = g ? body.id : body.singleValueExtendedProperties[0].value;
      if (g && !/^[a-v0-9]{5,1024}$/.test(marker)) return this.say(400, {});
      if ([...this.events.values()].some((e) => e.marker === marker)) return this.say(409, {});
      const e: Ev = { id: g ? marker : `ms-${this.events.size + 1}`, cal, marker, title: "", place: "", text: "", start: "", end: "", day: false, v: 1, at: ++this.clock, gone: false };
      this.events.set(e.id, e); this.put(e, body); return this.say(200, show(e));
    }
    const e = this.events.get(id); if (!e || (e.gone && !g)) return this.say(404, {});
    if (method === "GET") return this.say(200, show(e));
    if (e.gone) return this.say(410, {});
    if (match && match !== this.etag(e)) return this.say(412, {});
    if (method === "DELETE") { this.touch(e, { gone: true }); return this.say(204, null); }
    this.touch(e, {}); this.put(e, body); return this.say(200, show(e));
  }
  put(e: Ev, b: Record<string, never> & { start?: { date?: string; dateTime?: string; timeZone?: string } | null; end?: { date?: string; dateTime?: string } }) {
    const x = b as unknown as { summary?: string; subject?: string; location?: string | { displayName: string }; description?: string; body?: { content: string }; isAllDay?: boolean; start?: { date?: string; dateTime?: string }; end?: { date?: string; dateTime?: string } };
    e.title = x.summary ?? x.subject ?? e.title; e.place = typeof x.location === "string" ? x.location : x.location?.displayName ?? e.place; e.text = x.description ?? x.body?.content ?? e.text;
    if (x.start && x.end) { e.day = x.isAllDay ?? Boolean(x.start.date); const t = (v: { date?: string; dateTime?: string }) => (e.day ? (v.date ?? v.dateTime!).slice(0, 10) + "T00:00:00.000Z" : new Date(/Z$/.test(v.dateTime!) ? v.dateTime! : `${v.dateTime}Z`).toISOString()); e.start = t(x.start); e.end = t(x.end); }
  }
  google = (e: Ev): object => (e.gone ? { id: e.id, status: "cancelled", etag: this.etag(e) } : { id: e.id, status: "confirmed", etag: this.etag(e), iCalUID: `${e.id}@google.com`, start: e.day ? { date: e.start.slice(0, 10) } : { dateTime: e.start.replace(".000Z", "+00:00") }, end: e.day ? { date: e.end.slice(0, 10) } : { dateTime: e.end } });
  microsoft = (e: Ev): object => (e.gone ? { id: e.id, "@removed": { reason: "deleted" } } : { id: e.id, "@odata.etag": this.etag(e), iCalUId: `uid-${e.id}`, isAllDay: e.day, start: { dateTime: `${e.start.slice(0, 19)}.0000000`, timeZone: "UTC" }, end: { dateTime: `${e.end.slice(0, 19)}.0000000`, timeZone: "UTC" } });
  list(u: URL, cal: string, show: (e: Ev) => object): Response {
    const g = this.p === "google", q = u.searchParams, page = q.get(g ? "pageToken" : "$skiptoken"), since = q.get(g ? "syncToken" : "$deltatoken"), from = Number((page ? page.split(":")[0] : since) ?? 0), skip = page ? Number(page.split(":")[1]) : 0;
    if ((page || since) && from && from < this.oldest) return this.say(410, { error: { code: "syncStateNotFound" } });
    const all = [...this.events.values()].filter((e) => e.cal === cal && e.at > from && (from > 0 || !e.gone)).sort((a, b) => a.at - b.at), part = all.slice(skip, skip + this.pageSize), more = all.length > skip + this.pageSize;
    if (g) return this.say(200, { items: part.map(show), ...(more ? { nextPageToken: `${from}:${skip + this.pageSize}` } : { nextSyncToken: String(this.clock) }) });
    const base = `https://graph.microsoft.com/v1.0/me/calendars/${cal}/calendarView/delta`;
    return this.say(200, { value: part.map(show), ...(more ? { "@odata.nextLink": `${base}?$skiptoken=${from}:${skip + this.pageSize}` } : { "@odata.deltaLink": `${base}?$deltatoken=${this.clock}` }) });
  }
}

// ---------------------------------------------------------------- signing in
for (const p of ["google", "microsoft"] as const) {
  const u = new URL(authorizeUrl(p, "https://crm.example.com/api/calendar-sync/callback", "state-1", "verifier-1")), scope = u.searchParams.get("scope")!;
  check(u.searchParams.get("code_challenge") === createHash("sha256").update("verifier-1").digest("base64url") && u.searchParams.get("code_challenge_method") === "S256" && u.searchParams.get("state") === "state-1" && !u.search.includes("verifier-1") && !u.search.includes("secret"), `${p}: the sign-in carries a state and a PKCE challenge, never the verifier or a key`, u.search);
  check(p === "google" ? scope === "openid email https://www.googleapis.com/auth/calendar.app.created" : scope === "openid email offline_access https://graph.microsoft.com/Calendars.ReadWrite", `${p}: only the permission for calendar entries is asked for`, scope);
  let sent = new URLSearchParams(), scopes = p === "google" ? "openid https://www.googleapis.com/auth/calendar.app.created" : "openid Calendars.ReadWrite";
  const fake = (async (_u: string, i: RequestInit) => { sent = i.body as URLSearchParams; return Response.json({ access_token: "a", refresh_token: "r", scope: scopes, id_token: `h.${Buffer.from(JSON.stringify({ sub: "s1", email: "pat@example.com" })).toString("base64url")}.s` }); }) as typeof fetch;
  const t = await exchangeCode(p, "code-1", "verifier-1", "https://crm.example.com/cb", fake);
  check(t.refresh === "r" && t.email === "pat@example.com" && !t.account.includes("s1") && sent.get("code_verifier") === "verifier-1", `${p}: the code is exchanged together with the verifier`);
  scopes = "openid"; check(await exchangeCode(p, "c", "v", "x", fake).then(() => false, (e) => /permission was not given/.test(e.message)), `${p}: without the calendar permission nothing is connected`);
  const bad = (async () => Response.json({ error: "invalid_client" }, { status: 401 })) as typeof fetch;
  check(await refreshAccess(p, "r", bad).then(() => false, (e) => e instanceof CalendarError && e.kind === "refused"), `${p}: a wrong company key is not taken for a person who left`);
  let called = 0; const api = calendarApi(p, "a", (async () => { called++; return Response.json({}); }) as typeof fetch);
  if (p === "microsoft") check(await api.changes("c", "https://evil.example.com/x", new Date()).then(() => false, () => called === 0), "microsoft: a stored address outside Microsoft is never called");
}
{ const keep = process.env.GOOGLE_CALENDAR_CLIENT_SECRET; delete process.env.GOOGLE_CALENDAR_CLIENT_SECRET; check(!calendarReady("google") && calendarReady("microsoft"), "Without its keys a provider is not offered"); process.env.GOOGLE_CALENDAR_CLIENT_SECRET = keep; }

// ---------------------------------------------------------------- the whole way, with the real database functions
const DB = process.env.TEST_DB;
if (!DB) console.log("SKIP  The sync itself: set TEST_DB to a database made by tests/db/run.sh");
else if (!/^mb_/.test(DB)) throw new Error("TEST_DB must be a throwaway test database (mb_...).");
else for (const p of ["google", "microsoft"] as const) await story(p);

function sql(text: string, as = "postgres", who?: string): string {
  const setup = as === "postgres" ? "" : `set role ${as}; set request.jwt.claims = '${JSON.stringify(who ? { sub: who, role: as, aal: "aal2" } : { role: as })}';`;
  const r = spawnSync("psql", ["-X", "-q", "-A", "-t", "-v", "ON_ERROR_STOP=1", "-d", DB!, "-c", `${setup}${text}`], { encoding: "utf8", env: { ...process.env, PGOPTIONS: "-c client_min_messages=warning" } });
  if (r.status !== 0) throw new Error(r.stderr.trim()); return r.stdout.trim();
}
async function story(p: Provider) {
  const lit = (v: unknown) => (v === null || v === undefined ? "null" : `'${(typeof v === "object" ? JSON.stringify(v) : String(v)).replace(/'/g, "''")}'`);
  const admin = { rpc: async (n: string, a: Record<string, unknown> = {}) => { try { const out = sql(`select public.${n}(${Object.entries(a).map(([k, v]) => `${k} => ${lit(v)}`).join(", ")})`, "service_role"); let data: unknown = out || null; try { data = JSON.parse(out); } catch { /* text */ } return { data, error: null }; } catch (e) { return { data: null, error: { message: (e as Error).message } }; } } } as never;
  const say = (ok: boolean, msg: string, seen?: unknown) => check(ok, `${p}: ${msg}`, seen);
  const me = randomUUID(), other = randomUUID(), tag = me.slice(0, 6), s = new Service(p), account = randomUUID();
  sql(`insert into auth.users (id, email, raw_app_meta_data) values ('${me}', 'cal-${tag}@example.com', '{"role":"staff","full_name":"Cal ${tag}"}'), ('${other}', 'cal2-${tag}@example.com', '{"role":"staff","full_name":"Cal2 ${tag}"}');
    insert into public.module_grants (profile_id, module, action, reason) select x, 'merchants', a, 'Test' from unnest(array['${me}','${other}']::uuid[]) x, unnest(array['view','edit']) a on conflict do nothing;
    insert into public.processors (name, visibility) values ('Cal dark ${tag}', 'locked') on conflict do nothing;
    insert into public.programs (processor_id, name) select id, 'P' from public.processors where name = 'Cal dark ${tag}' on conflict do nothing;
    insert into public.merchants (mid, dba_name, processor_id, program_id, status) select 'CD-${tag}', 'Dark Cafe', r.id, g.id, 'active' from public.processors r join public.programs g on g.processor_id = r.id where r.name = 'Cal dark ${tag}' limit 1`);
  const dark = sql(`select id from public.merchants where mid = 'CD-${tag}'`);
  const one = (t: string) => sql(t).split("\n")[0];
  const meeting = (title: string, days: number, extra = "null") => one(`insert into public.meetings (title, location, starts_at, ends_at, owner_id, merchant_id) values ('${title}', 'Room 1', date_trunc('hour', now()) + interval '${days} days', date_trunc('hour', now()) + interval '${days} days 45 minutes', '${me}', ${extra}) returning id`);
  const task = (title: string, due: string, extra = "null", rest = "") => one(`insert into public.tasks (title, assigned_to, ${rest ? "recurrence, " : ""}due_at, merchant_id) values ('${title}', '${me}', ${rest ? `'${rest}', ` : ""}${due}, ${extra}) returning id`);
  const connect = () => { s.revoked = false; s.refresh = "refresh-1"; return sql(`select public.cal_connect('${me}', '${p}', '${account}', 'pat@example.com', ${lit(encryptBlob(Buffer.from("refresh-1")))})`, "service_role"); };
  const due = () => sql(`update public.calendar_connections set next_run_at = now(), fails = 0, lease_until = null where profile_id = '${me}'`);
  const run = async (ms = 60_000) => { due(); s.calls = []; const r = await syncCalendars(admin, { profile: me, f: s.fetch, ms }); return r as { people: number; written: number; refused: number; waiting: number }; };
  const conflicts = () => JSON.parse(sql(`select coalesce(json_agg(c), '[]') from public.calendar_conflicts() c`, "authenticated", me)) as { item: number; what: string; title: string; kind: string; record_id: string; movable: boolean }[];
  const conn = (c: string) => sql(`select ${c} from public.calendar_connections where profile_id = '${me}' order by created_at desc limit 1`);
  const keep = (item: number) => sql(`select public.keep_crm_time(${item})`, "authenticated", me);
  const hour = 3_600_000, later = (v: string, h: number) => new Date(Date.parse(v) + h * hour).toISOString();

  // ---- first sync, interrupted twice
  const m1 = meeting("Visit Meadow Bakery", 5), m2 = meeting("Call Harbor Cafe", 6), mDark = meeting("Dark plan", 7, `'${dark}'`);
  const t1 = task("Send statement", "date_trunc('hour', now()) + interval '8 days'", "null", "weekly"), t2 = task("Dark work", "date_trunc('hour', now()) + interval '9 days'", `'${dark}'`);
  sql(`insert into public.tasks (title, assigned_to, due_on) values ('Whole day', '${me}', current_date + 10), ('No date', '${me}', null)`);
  connect();
  let creates = 0; const cut = (after: number) => { creates = 0; s.faults = [{ when: (m, q) => /\/events/.test(q) && m === "POST" && ++creates > after, how: "down", times: 99 }]; };
  cut(2); let r = await run(); const firstLeft = s.live().length;
  say(r.waiting === 1 && firstLeft === 2 && conn("last_error").includes("did not answer") && conn("last_sync_at") === "", "An interrupted sync stops, says so and does not claim to be up to date", { r, firstLeft });
  cut(1); await run(); s.faults = []; r = await run();
  say(s.live().length === 6 && new Set(s.live().map((e) => e.marker)).size === 6 && conn("last_error") === "" && conn("last_sync_at") !== "", "[V04] After two interruptions each meeting and dated task has exactly one entry", s.live().map((e) => e.title));
  await run(); say(s.writes() === 0, "[V04] With nothing changed nothing is written", s.calls);
  const secret = s.live().filter((e) => ["Meeting", "Task"].includes(e.title));
  say(secret.length === 2 && secret.every((e) => !e.place && !e.text) && !JSON.stringify(s.live()).includes("Dark") && s.named("Visit Meadow Bakery")[0].text === `Open in the CRM: https://crm.example.com/meetings?id=${m1}`, "[V04] A private record is only \"Meeting\" or \"Task\", without place or link");
  const whole = s.named("Task: Whole day")[0]; say(whole.day && Date.parse(whole.end) - Date.parse(whole.start) === 24 * hour, "A date without an hour is a whole day", whole);
  if (p === "microsoft") say(s.refresh !== "refresh-1" && r.people === 1, "The renewed sign-in key is kept for the next run");

  // ---- daylight saving, and one date of a series
  let change = 0; for (let d = 20; d < 390 && !change; d++) { const off = (n: number) => new Date(Date.UTC(new Date().getUTCFullYear(), new Date().getUTCMonth(), new Date().getUTCDate() + n, 17)).toLocaleString("en-US", { timeZone: "America/New_York", hour: "numeric", hourCycle: "h23" }); if (off(d) !== off(d + 1)) change = d; }
  const wall = (n: number) => `((current_date + ${n}) + time '09:00') at time zone 'America/New_York'`;
  sql(`update public.tasks set status = 'done' where id = '${t1}'`); const t1b = sql(`select id from public.tasks where previous_task_id = '${t1}'`); sql(`update public.tasks set due_at = ${wall(change)} where id = '${t1b}'`);
  sql(`update public.meetings set starts_at = ${wall(change + 1)}, ends_at = ${wall(change + 1)} + interval '45 minutes', change_reason = 'Test' where id = '${m2}'`);
  await run(); if (!s.named("Task: Send statement").length) await run();
  const before = s.named("Task: Send statement")[0], after = s.named("Call Harbor Cafe")[0], clock = (v: string) => new Date(v).toLocaleTimeString("en-US", { timeZone: "America/New_York", hour: "2-digit", minute: "2-digit", hourCycle: "h23" });
  say(change > 0 && clock(before.end) === "09:00" && clock(after.start) === "09:00" && Math.abs(Date.parse(after.start) - Date.parse(before.end)) !== 24 * hour, "[V04] Nine in the morning stays nine in the morning on both sides of the clock change", { change, before, after });
  say(s.named("Task: Send statement").length === 1 && !s.live().some((e) => e.end === new Date(sql(`select due_at from public.tasks where id = '${t1}'`)).toISOString()), "A finished date of a series leaves the calendar, the next one is there once");
  sql(`update public.tasks set due_at = due_at + interval '1 hour' where id = '${t1b}'`); const versions = new Map(s.live().map((e) => [e.id, e.v])); await run();
  say(s.writes() === 1 && s.live().filter((e) => versions.get(e.id) !== e.v).length === 1, "[V04] Changing one date changes that one entry", s.calls);

  // ---- moved and deleted in the calendar
  const e1 = s.named("Visit Meadow Bakery")[0], crm = sql(`select starts_at from public.meetings where id = '${m1}'`), old = { start: e1.start, end: e1.end };
  s.touch(e1, { start: later(e1.start, 2), end: later(e1.end, 2) }); await run(); await run();
  let c = conflicts();
  say(c.length === 1 && c[0].what === "moved" && c[0].movable && sql(`select starts_at from public.meetings where id = '${m1}'`) === crm && s.writes() === 0, "[V25] A moved entry is one question for the person; the CRM time stays", c);
  sql(`update public.meetings set merchant_id = '${dark}' where id = '${m1}'`); await run();
  say(e1.title === "Meeting" && !e1.place && !e1.text && e1.start === later(old.start, 2) && conflicts().length === 1, "A record that becomes private loses its name in the calendar at once, also while the question is open", e1);
  sql(`update public.meetings set merchant_id = null where id = '${m1}'`); await run();
  keep(conflicts()[0].item); await run();
  say(e1.start === old.start && !conflicts().length && s.named("Visit Meadow Bakery").length === 1, "\"Keep CRM time\" puts the entry back");
  s.touch(e1, { start: later(old.start, 3), end: later(old.end, 3) }); await run(); c = conflicts();
  sql(`update public.meetings set starts_at = '${e1.start}', ends_at = '${e1.end}', change_reason = 'Moved in the calendar' where id = '${m1}'`, "authenticated", me); await run();
  say(c.length === 1 && !conflicts().length && s.writes() === 0 && e1.start === later(old.start, 3), "\"Use calendar time\" moves the meeting and leaves the entry alone", s.calls);
  const et = s.named("Task: Whole day")[0], day = sql(`select due_on from public.tasks where title = 'Whole day' and assigned_to = '${me}'`), whole2 = c.length;
  s.touch(et, { gone: true }); await run(); await run(); c = conflicts();
  say(whole2 === 1 && c.length === 1 && c[0].what === "deleted" && !c[0].movable && !s.named("Task: Whole day").length && sql(`select due_on || status from public.tasks where title = 'Whole day' and assigned_to = '${me}'`) === `${day}open`, "[V25] A deleted entry never touches the task or its deadline, and is not put back unasked", c);
  keep(c[0].item); await run(); await run(); say(s.named("Task: Whole day").length === 1 && !conflicts().length, "Put back once when the person wants it");

  // ---- changed between reading and writing
  const e2 = s.named("Call Harbor Cafe")[0], mine = later(e2.start, 5);
  sql(`update public.meetings set starts_at = starts_at + interval '1 hour', ends_at = ends_at + interval '1 hour', change_reason = 'Test' where id = '${m2}'`);
  s.faults = [{ when: (m) => m === "PATCH", how: 0, times: 1, before: () => s.touch(e2, { start: mine, end: later(e2.end, 5) }) }]; await run(); s.faults = [];
  say(e2.start === mine && conflicts().length === 1, "[V25] A change made in the calendar at the same moment is asked about, not written over", { e2, c: conflicts() });
  keep(conflicts()[0].item); await run();

  // ---- stale offline edit after disconnecting, with an expired marker
  sql("select public.disconnect_calendar()", "authenticated", me); s.calls = []; due(); await syncCalendars(admin, { profile: me, f: s.fetch });
  say(s.calls.length === 0 && sql(`select count(*) from public.calendar_tokens t join public.calendar_connections c on c.id = t.connection_id where c.profile_id = '${me}'`) === "0", "Disconnecting deletes the key and stops every call");
  const count = s.live().length, e3 = s.named("Task: Send statement")[0], deadline = sql(`update public.tasks set due_at = due_at + interval '1 day' where id = '${t1b}' returning due_at`);
  s.touch(e3, { start: later(e3.start, -4), end: later(e3.end, -4) }); s.touch(whole2 ? s.named("Task: Whole day")[0] : e3, { gone: true }); s.oldest = s.clock + 1; s.clock += 5;
  connect(); await run(); await run(); sql("select public.disconnect_calendar()", "authenticated", me); connect(); await run(); c = conflicts();
  say(s.live().length === count - 1 && c.length === 2 && sql(`select due_at from public.tasks where id = '${t1b}'`) === deadline.split("\n")[0], "[V25] After reconnecting twice a stale edit is flagged once, nothing is doubled and the deadline stands", { n: s.live().length, count, c });
  sql("select set_config('mb.task_internal', 'on', false); update public.tasks set due_at = now() - interval '1 hour' where id = '" + t1b + "'"); sql("select public.run_monitors()");
  say(sql(`select count(*) from public.alerts where dedupe_key = 'task-overdue:${t1b}' and resolved_at is null`) === "1", "[V25] The missed deadline is escalated although the entry was moved");
  for (const x of conflicts()) keep(x.item); await run();

  // ---- unclear answers
  const m4 = meeting("Lost answer", 11); s.faults = [{ when: (m, q) => m === "POST" && q.includes("/events"), how: "lost", times: 1 }]; await run(); say(s.named("Lost answer").length === 1 && conn("last_error") === "", "[V04] A lost answer is looked up in the same run");
  const m5 = meeting("Lost twice", 12); s.faults = [{ when: (m, q) => m === "POST" && q.includes("/events"), how: "lost", times: 1 }, { when: (m, q) => m === "GET" && q.includes("mbcrm"), how: "down", times: 1 }]; r = await run();
  say(r.waiting === 1 && s.calls.filter((x) => x.startsWith("POST") && x.includes("/events")).length === 1, "One retry for each change, then a pause", s.calls); s.faults = []; await run(); await run();
  say(s.named("Lost twice").length === 1 && !s.calls.some((x) => x.startsWith("POST") && x.includes("/events")), "[V04] and the next run finds the entry in place of making a second one", s.calls);

  // ---- limits
  const m6 = meeting("Busy hour", 13); s.faults = [{ when: (m, q) => m === "POST" && q.includes("/events"), how: 429, times: 9, wait: "1200" }]; r = await run(); const posts = s.calls.filter((x) => x.includes("/events") && x.startsWith("POST")).length;
  s.calls = []; await syncCalendars(admin, { profile: me, f: s.fetch }); await syncCalendars(admin, { f: s.fetch });
  say(posts === 1 && s.calls.length === 0 && conn("next_run_at > now() + interval '19 minutes'") === "t", "[V04] \"Too many calls\" stops at once and waits as long as asked, also for \"Sync now\"", { posts, calls: s.calls });
  s.faults = [{ when: (m, q) => m === "POST" && q.includes("/events"), how: 400, times: 9 }]; await run(); await run(); s.calls = []; await run(); say(!s.calls.some((x) => x.startsWith("POST") && x.includes("/events")) && sql("select public.calendar_refused()", "authenticated", me) === "1", "An entry the calendar refuses twice is left alone and shown", s.calls);
  s.faults = []; sql(`update public.meetings set title = 'Busy hour 2' where id = '${m6}'`); await run(); say(s.named("Busy hour 2").length === 1, "until it changes");

  // ---- cancelled, handed over
  sql(`update public.meetings set status = 'cancelled', outcome = 'Off' where id = '${m4}'; update public.meetings set owner_id = '${other}' where id = '${m5}'; update public.tasks set status = 'cancelled' where id = '${t2}'`); await run();
  say(!s.named("Lost answer").length && !s.named("Lost twice").length && !s.named("Task").length, "Cancelled and handed over items leave the calendar");

  // ---- the same calendar is also read by address
  const uid = p === "google" ? `${e1.id}@google.com` : `uid-${e1.id}`, key = `ics:${createHash("sha256").update(`${me}|${uid}`).digest("hex").slice(0, 40)}`;
  sql(`insert into public.meetings (external_id, title, starts_at, ends_at, owner_id) values ('${key}', 'Copy', now(), now() + interval '1 hour', '${me}'), ('ics:own-${tag}', 'Dentist', now() + interval '1 day', now() + interval '2 days', '${me}') on conflict (external_id) do update set title = excluded.title`, "authenticated", me); await run();
  say(sql(`select string_agg(title, ',') from public.meetings where owner_id = '${me}' and external_id is not null`) === "Dentist" && !s.named("Dentist").length, "Our own entry is not read back in as a meeting, and a read-in meeting is not sent out");

  // ---- access taken away
  const n = s.live().length, last = conn("last_sync_at"); s.revoked = true; await run(); await run();
  say(conn("status") === "reconnect" && conn("last_sync_at") === last && sql(`select count(*) from public.alerts where profile_id = '${me}' and kind = 'calendar_access'`) === "1" && sql(`select count(*) from public.calendar_tokens t join public.calendar_connections c on c.id = t.connection_id where c.profile_id = '${me}'`) === "0", "Access taken away: one notice, the last good time stays, the dead key is deleted");
  connect(); await run(); say(s.live().length === n && s.writes() === 0 && sql(`select count(*) from public.alerts where profile_id = '${me}' and kind = 'calendar_access' and resolved_at is null`) === "0", "Connecting again goes on without a double entry", s.calls);
  s.calendars.clear(); for (const e of s.live()) e.gone = true; await run(); say(conn("status") === "reconnect" && !conflicts().length, "A deleted CRM calendar is one notice, not one question for each entry"); connect(); await run(); await run(); say(s.live().length === n && s.calendars.size === 1, "and comes back complete after connecting again", s.live().length);

  // ---- leaving
  sql(`update public.profiles set active = false where id = '${me}'`); s.calls = []; due(); await syncCalendars(admin, { profile: me, f: s.fetch });
  say(s.calls.length === 0 && conn("status") === "disconnected" && sql(`select count(*) from public.calendar_tokens t join public.calendar_connections c on c.id = t.connection_id where c.profile_id = '${me}'`) === "0", "A login that is switched off stops the sync and deletes the key");
  void [mDark, m1];
}
console.log(failures ? `\n${failures} FAILED` : `\nCALENDAR TESTS PASSED${DB ? "" : " (without the database part)"}`); process.exit(failures ? 1 : 0);
