import { zoned } from "@/lib/time";

/** Turns a short spoken note into a proposed task. Plain rules, no service; the person confirms the result. */
export type ProposedTask = {
  title: string; due_on: string | null; recurrence: "none" | "daily" | "weekly" | "monthly"; details: string;
  /** Hour in `tz`, when one was said. */
  due_time?: string | null; tz?: string;
  /** People and accounts the words fit. One means clear, more means the person has to choose. */
  people?: string[]; accounts?: string[];
  /** A name that fits nobody. */
  unknown?: string | null;
};
export const ZONES = [["America/New_York", "Eastern"], ["America/Chicago", "Central"], ["America/Denver", "Mountain"], ["America/Los_Angeles", "Pacific"]] as const;
type Named = readonly (readonly [id: string, name: string])[];
const DAYS = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"];
const MONTHS = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"];
const NUMBERS: Record<string, number> = { a: 1, an: 1, one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, ten: 10 };
const iso = (d: Date) => d.toISOString().slice(0, 10), pad = (n: number) => String(n).padStart(2, "0");
const plain = (s: string) => ` ${s.toLowerCase().replace(/[’']s\b/g, "").replace(/[^a-z0-9]+/g, " ").trim()} `;
const has = (text: string, name: string) => name.trim() !== "" && text.includes(name);

function timeOf(low: string): { time: string; tz: string } | null {
  let h = -1, mi = 0, end = 0, m: RegExpExecArray | null;
  if ((m = /\b(\d{1,2})(?::(\d{2}))? ?([ap])\.?m\b\.?/.exec(low))) { h = (Number(m[1]) % 12) + (m[3] === "p" ? 12 : 0); mi = Number(m[2] ?? 0); if (Number(m[1]) > 12) return null; }
  else if ((m = /\b(?:at|by|before) (\d{1,2}):(\d{2})\b/.exec(low))) { h = Number(m[1]); mi = Number(m[2]); if (h < 7) h += 12; }
  else if ((m = /\b(?:at|by|before) (\d{1,2})(?: o'?clock)?\b(?! ?(?:\/|%|\d|days?|weeks?|percent|accounts?|terminals?))/.exec(low))) { h = Number(m[1]); if (h < 7) h += 12; }  // "at 3" is an afternoon hour
  else if ((m = /\bnoon\b/.exec(low))) h = 12;
  if (!m || h < 0 || h > 23 || mi > 59) return null;
  end = m.index + m[0].length;
  const z = /^,? ?(?:(eastern|central|mountain|pacific)\b|([ecmp])[sd]?t\b)/.exec(low.slice(end)), letter = z && (z[1]?.[0] ?? z[2]);
  return { time: `${pad(h)}:${pad(mi)}`, tz: ZONES.find(([, l]) => l[0].toLowerCase() === letter)?.[0] ?? ZONES[0][0] };
}

/** People: a full name anywhere, or a first or last name after a word such as "ask" or "for". */
function peopleIn(text: string, team: Named) {
  const p = plain(text), full = team.filter(([, n]) => has(p, plain(n)));
  if (full.length) return { ids: full.map((x) => x[0]), unknown: null };
  for (const m of text.matchAll(/\b(?:tell|ask|have|remind|assign(?: this| it)? to|give(?: this| it)? to|for) ([\p{L}'-]+)/giu)) {
    const w = m[1].replace(/['’]s$/, "").toLowerCase(), hit = team.filter(([, n]) => plain(n).split(" ").includes(w));
    if (hit.length) return { ids: hit.map((x) => x[0]), unknown: null };
  }
  const who = /\b(?:[Tt]ell|[Aa]sk|[Rr]emind|[Aa]ssign(?: this| it)? to|[Gg]ive(?: this| it)? to) (\p{Lu}[\p{L}'-]+)/u.exec(text)?.[1] ?? null;
  return { ids: [] as string[], unknown: who };
}
/** Accounts: the full name, else the first two words of it. Only accounts the person may see are passed in. */
function accountsIn(text: string, accounts: Named) {
  const p = plain(text), names = accounts.map(([id, l]) => [id, plain(l.split(" · ")[0])] as const), full = names.filter(([, n]) => n.length > 5 && has(p, n));
  const longest = Math.max(0, ...full.map(([, n]) => n.length));
  const hits = full.length ? full.filter(([, n]) => n.length === longest) : names.filter(([, n]) => { const w = n.trim().split(" "); return w.length > 1 && has(p, ` ${w[0]} ${w[1]} `); });
  return hits.map((x) => x[0]).slice(0, 20);
}

export function proposeTask(text: string, now = new Date(), team: Named = [], accounts: Named = []): ProposedTask {
  const t = text.trim().replace(/\s+/g, " "), low = t.toLowerCase(), said = timeOf(low), tz = said?.tz ?? ZONES[0][0];
  const here = (d: Date) => d.toLocaleString("sv-SE", { timeZone: tz }), base = new Date(`${here(now).slice(0, 10)}T00:00:00Z`);
  const plus = (n: number) => iso(new Date(base.getTime() + n * 86_400_000));
  let due: string | null = null, time = said?.time ?? null, m: RegExpExecArray | null;
  if ((m = /\bin (\d{1,3}|an?|one|two|three|four|five|six|seven|ten) (hour|minute)s?\b/.exec(low))) {
    const at = here(new Date(now.getTime() + (NUMBERS[m[1]] ?? Number(m[1])) * (m[2] === "hour" ? 60 : 1) * 60_000));
    due = at.slice(0, 10); time = at.slice(11, 16);
  } else if ((m = /\b(\d{4}-\d{2}-\d{2})\b/.exec(low))) due = m[1];
  else if ((m = new RegExp(`\\b(${MONTHS.join("|")}) (\\d{1,2})(?:st|nd|rd|th)?\\b`).exec(low))) {
    let d = new Date(Date.UTC(base.getUTCFullYear(), MONTHS.indexOf(m[1]), Number(m[2])));
    if (d < base) d = new Date(Date.UTC(base.getUTCFullYear() + 1, MONTHS.indexOf(m[1]), Number(m[2])));
    due = iso(d);
  } else if (/\btomorrow\b/.test(low)) due = plus(1);
  else if (/\b(today|tonight|this afternoon)\b/.test(low)) due = plus(0);
  else if ((m = /\bin (\d{1,3}|one|two|three|four|five|six|seven|ten) (day|week)s?\b/.exec(low))) due = plus((NUMBERS[m[1]] ?? Number(m[1])) * (m[2] === "week" ? 7 : 1));
  else if ((m = new RegExp(`\\b(next )?(${DAYS.join("|")})\\b`).exec(low))) due = plus(((DAYS.indexOf(m[2]) - base.getUTCDay() + 7) % 7 || 7));
  else if (/\bnext week\b/.test(low)) due = plus(7);
  // An hour without a day is the next time the clock shows it.
  if (time && !due) { const [h, mi] = time.split(":").map(Number); due = zoned(base.getUTCFullYear(), base.getUTCMonth() + 1, base.getUTCDate(), h, mi, tz) > now ? plus(0) : plus(1); }
  const recurrence = /\bevery day\b|\bdaily\b/.test(low) ? "daily" : /\bevery week\b|\bweekly\b/.test(low) || new RegExp(`\\bevery (${DAYS.join("|")})\\b`).test(low) ? "weekly" : /\bevery month\b|\bmonthly\b/.test(low) ? "monthly" : "none";
  const first = t.split(/(?<=[.!?])\s/)[0].replace(/^(please |remind me to |i need to |we need to |note to self[,:]? |can you )+/i, "").replace(/[.!?]$/, "");
  const who = peopleIn(t, team), found = accountsIn(t, accounts), names = accounts.map(([, l]) => plain(l));
  // "Ask Harbor Cafe for …" names an account, not a colleague.
  const unknown = who.unknown && !names.some((n) => n.includes(plain(who.unknown!))) ? who.unknown : null;
  return { title: (first[0]?.toUpperCase() ?? "") + first.slice(1, 160), due_on: due, recurrence, details: t, due_time: time, tz, people: who.ids, accounts: found, unknown };
}
