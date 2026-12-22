import "server-only";
import type { SupabaseClient } from "@supabase/supabase-js";
import { CalendarError, calendarApi, calendarReady, anyCalendarReady, refreshAccess, type CalendarApi, type Entry, type Provider, type Remote } from "./calendar";
import { decryptBlob, encryptBlob, sha256, type VaultBlob } from "./crypto";

/**
 * Carries out what the database decides: cal_incoming compares what the calendar reports, cal_plan says what to write.
 * Reading comes before writing, so a move made in the calendar is seen before anything of ours is written over it.
 */
type Fetcher = typeof fetch;
type Db = Pick<SupabaseClient, "rpc">;
type Claim = { id: string; profile_id: string; provider: Provider; calendar_ref: string | null; cursor: string | null; window_end: string | null; blob: VaultBlob };
type Op = Omit<Entry, "link"> & { item: number; op: "create" | "update" | "delete"; marker: string; event_id: string | null; old_event_id: string | null; etag: string | null; tried: boolean; href: string | null; text_hash: string; times: boolean; hash: string };
const DAY = 86_400_000, PAGES = 5, WRITES = 20, EVERY = 240;
const is = (e: unknown, ...kinds: string[]) => e instanceof CalendarError && kinds.includes(e.kind);

async function db<T>(admin: Db, name: string, args: Record<string, unknown>): Promise<T> { const { data, error } = await admin.rpc(name, args); if (error) throw new Error(error.message); return data as T; }
const strip = (events: (Remote | null)[]) => events.filter((e) => e !== null).map(({ event_id, etag, deleted, starts, ends, all_day }) => ({ event_id, etag, deleted, starts, ends, all_day }));

async function write(admin: Db, api: CalendarApi, c: Claim, cal: string, o: Op) {
  const told = (e: Remote | null) => db(admin, "cal_incoming", { p_id: c.id, p_events: strip([e ?? { event_id: o.event_id!, etag: null, deleted: true }]) });
  const saved = (r: Remote, ours: boolean) => db(admin, "cal_saved", { p_item: o.item, p_event: r.event_id, p_etag: ours ? r.etag : null, p_import: r.uid ? `ics:${sha256(`${c.profile_id}|${r.uid.slice(0, 200)}`).slice(0, 40)}` : null, p_text: ours ? o.text_hash : null, p_starts: o.starts, p_ends: o.ends, p_all_day: o.all_day, p_times: o.times });
  if (o.op === "delete") {
    if (o.old_event_id) await api.remove(cal, o.old_event_id);
    const id = o.event_id ?? (o.tried ? (await api.find(cal, o.marker))?.event_id : null);
    if (id) await api.remove(cal, id);
    return db(admin, "cal_removed", { p_item: o.item });
  }
  const base = process.env.NEXT_PUBLIC_SITE_URL?.replace(/\/$/, ""), entry: Entry = { ...o, link: o.href && base ? base + o.href : null };
  if (o.op === "update") {
    try { return await saved(await api.update(cal, o.event_id!, o.etag, entry, o.times), true); }
    // Somebody changed or deleted it in the meantime: look at it first, and write over nothing.
    catch (e) { if (is(e, "changed", "gone", "stale")) return told(await api.get(cal, o.event_id!)); throw e; }
  }
  if (o.old_event_id) await api.remove(cal, o.old_event_id);
  // An earlier try may have worked without us knowing.
  let found = o.tried ? await api.find(cal, o.marker) : null;
  if (!found) try { return await saved(await api.create(cal, o.marker, entry), true); } catch (e) { if (!is(e, "exists")) throw e; found = await api.find(cal, o.marker); if (!found) throw e; }
  await saved(found, false);
  await told(found);
}

async function syncOne(admin: Db, c: Claim, end: number, f: Fetcher) {
  const refresh = decryptBlob(c.blob).toString("utf8"), t = await refreshAccess(c.provider, refresh, f);
  if (t.refresh_token && t.refresh_token !== refresh) await db(admin, "cal_token", { p_id: c.id, p_blob: encryptBlob(Buffer.from(t.refresh_token)) });
  const api = calendarApi(c.provider, t.access_token, f);
  let cal = c.calendar_ref, written = 0, refused = 0;
  if (!cal) {
    try { cal = await api.makeCalendar(); } catch (e) { throw is(e, "gone") ? new CalendarError("This account has no calendar.", "refused") : e; }
    await db(admin, "cal_calendar", { p_id: c.id, p_ref: cal }); }

  // Microsoft reports a fixed stretch of time, so everything is read again before it runs out.
  let cursor = c.provider === "microsoft" && c.window_end && Date.parse(c.window_end) < Date.now() + 200 * DAY ? null : c.cursor, more = true, again = false;
  const windowEnd = new Date(Date.now() + 400 * DAY);
  for (let n = 0; n < PAGES && more && Date.now() < end; n++) {
    let page;
    try { page = await api.changes(cal, cursor, windowEnd); }
    catch (e) {
      if (is(e, "stale", "refused") && cursor && !again) { cursor = null; again = true; continue; }
      if (is(e, "gone")) throw new CalendarError("The CRM calendar was deleted.", "gone");
      throw e;
    }
    await db(admin, "cal_incoming", { p_id: c.id, p_events: strip(page.events), p_cursor: page.cursor, p_first: !cursor, p_more: page.more, p_window: windowEnd.toISOString() });
    ({ cursor, more } = page);
  }
  if (!more) for (const id of await db<string[]>(admin, "cal_missing", { p_id: c.id })) {
    if (Date.now() >= end) break;
    await db(admin, "cal_incoming", { p_id: c.id, p_events: strip([(await api.get(cal, id)) ?? { event_id: id, etag: null, deleted: true }]) });
  }
  // Nothing is written until all waiting changes were read.
  const plan = more ? [] : await db<Op[]>(admin, "cal_plan", { p_id: c.id, p_limit: WRITES });
  let left = more || plan.length === WRITES;
  for (const o of plan) {
    if (Date.now() >= end) { left = true; break; }
    try {
      try { await write(admin, api, c, cal, o); }
      catch (e) { if (!is(e, "unclear") || Date.now() >= end) throw e; await write(admin, api, c, cal, { ...o, tried: true }); }   // one retry
      written++;
    } catch (e) {
      if (!is(e, "refused", "exists", "gone")) throw e;
      refused++; await db(admin, "cal_failed", { p_item: o.item, p_hash: o.hash, p_error: (e as Error).message });
    }
  }
  return { written, refused, left };
}

/** One person after another, whoever waited longest first. Stops starting new calls after `ms`; the next run goes on from there. With `profile`, only that person. */
export async function syncCalendars(admin: Db, { profile = null, ms = 9_000, f = fetch }: { profile?: string | null; ms?: number; f?: Fetcher } = {}) {
  if (!anyCalendarReady()) return { skipped: "not configured" };
  const end = Date.now() + ms, out = { people: 0, written: 0, refused: 0, waiting: 0 }; let broken: unknown = null;
  while (Date.now() < end) {
    const c = await db<Claim | null>(admin, "cal_claim", { p_profile: profile });
    if (!c) break;
    const finish = (p_result: string, p_error: string | null, p_wait: number) => db(admin, "cal_finish", { p_id: c.id, p_result, p_error, p_wait });
    try {
      if (!calendarReady(c.provider)) throw new CalendarError("The calendar keys are missing on the server.", "refused");
      const r = await syncOne(admin, c, end, f);
      out.people++; out.written += r.written; out.refused += r.refused;
      // More to do comes with the next run, after the others had their turn.
      await finish("ok", null, r.left ? 1 : EVERY);
      if (profile && !r.left) break;
    } catch (e) {
      if (is(e, "revoked")) await finish("revoked", null, 0);
      else if (is(e, "gone")) await finish("calendar_gone", null, 0);
      else { out.waiting++; await finish("wait", e instanceof CalendarError ? e.message : "The calendar could not be synced.", e instanceof CalendarError ? e.wait : 0); if (!(e instanceof CalendarError)) broken ??= e; }
      if (profile) break;
    }
  }
  if (broken) throw broken;
  return out;
}
