import "server-only";
import { zoned } from "@/lib/time";

const esc = (s: string) => s.replace(/\\/g, "\\\\").replace(/\n/g, "\\n").replace(/([,;])/g, "\\$1");
const stamp = (d: Date) => d.toISOString().replace(/[-:]|\.\d{3}/g, "");
const fold = (l: string) => l.match(/.{1,70}/gu)!.join("\r\n ");

export type FeedItem = { uid: string; title: string; start: Date; end?: Date; allDay?: boolean; location?: string | null };
/** One entry for a meeting. Without `open`, the record is private and only the time is shown. */
export const meetingItem = (m: { id: string; title: string; location: string | null; starts_at: string; ends_at: string }, open: boolean): FeedItem => ({ uid: m.id, title: open ? m.title : "Meeting", location: open ? m.location : null, start: new Date(m.starts_at), end: new Date(m.ends_at) });
/** One entry for a dated task: half an hour up to an exact deadline, or the whole day. */
export const taskItem = (t: { id: string; title: string; due_on: string; due_at: string | null }, open: boolean): FeedItem => {
  const title = open ? `Task: ${t.title}` : "Task", uid = `task-${t.id}`;
  return t.due_at ? { uid, title, start: new Date(Date.parse(t.due_at) - 30 * 60_000), end: new Date(t.due_at) } : { uid, title, start: new Date(`${t.due_on}T00:00:00Z`), allDay: true };
};
export function buildIcs(items: FeedItem[]) {
  const out = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Merchant Bloom//CRM//EN", "X-WR-CALNAME:Merchant Bloom"];
  for (const i of items) {
    const day = i.start.toISOString().slice(0, 10).replace(/-/g, "");
    out.push("BEGIN:VEVENT", `UID:${i.uid}@merchant-bloom`, `DTSTAMP:${stamp(new Date())}`, i.allDay ? `DTSTART;VALUE=DATE:${day}` : `DTSTART:${stamp(i.start)}`,
      ...(i.end && !i.allDay ? [`DTEND:${stamp(i.end)}`] : []), `SUMMARY:${esc(i.title)}`, ...(i.location ? [`LOCATION:${esc(i.location)}`] : []), "END:VEVENT");
  }
  return [...out, "END:VCALENDAR"].map(fold).join("\r\n") + "\r\n";
}

const HOSTS = ["calendar.google.com", "outlook.office365.com", "outlook.live.com"];
export function calendarUrl(v: string): string | null {
  try { const u = new URL(v.trim().replace(/^webcal:/i, "https:")); return u.protocol === "https:" && HOSTS.includes(u.hostname) && !u.port && !u.username ? u.toString() : null; } catch { return null; }
}

/** One-off events in the window. Repeating series are skipped (counted), so none is shown at a wrong time. */
export function parseIcs(text: string, from: Date, to: Date) {
  const lines = text.replace(/\r\n?/g, "\n").replace(/\n[ \t]/g, "").split("\n");
  const events: { uid: string; title: string; start: Date; end: Date; location: string | null }[] = []; let skipped = 0;
  let cur: Record<string, { v: string; p: string }> | null = null;
  for (const l of lines) {
    if (l === "BEGIN:VEVENT") { cur = {}; continue; }
    if (l === "END:VEVENT" && cur) {
      const time = (x?: { v: string; p: string }) => {
        const m: RegExpExecArray | null | undefined = x && /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})\d{2}(Z)?$/.exec(x.v); if (!m) return null;
        const n = m.slice(1, 6).map(Number); const tz = /TZID=([^;:]+)/.exec(x!.p)?.[1]?.replace(/"/g, "");
        return m[6] || !tz ? new Date(Date.UTC(n[0], n[1] - 1, n[2], n[3], n[4])) : zoned(n[0], n[1], n[2], n[3], n[4], tz);
      };
      const s = time(cur.DTSTART), e = time(cur.DTEND);
      if (cur.RRULE) skipped++;
      else if (s && cur.UID && cur.STATUS?.v !== "CANCELLED" && s >= from && s <= to) {
        const un = (v: string) => v.replace(/\\n/gi, " ").replace(/\\([,;\\])/g, "$1");
        events.push({ uid: cur.UID.v.slice(0, 200), title: un(cur.SUMMARY?.v || "Busy").slice(0, 200), start: s, end: e && e > s ? e : new Date(s.getTime() + 30 * 60_000), location: cur.LOCATION ? un(cur.LOCATION.v).slice(0, 200) : null });
      }
      cur = null; continue;
    }
    const m: RegExpExecArray | null = cur && /^([A-Z-]+)((?:;[^:]*)?):(.*)$/.exec(l);
    if (m && !(m[1] in cur!)) cur![m[1]] = { v: m[3], p: m[2] };
  }
  return { events, skipped };
}
