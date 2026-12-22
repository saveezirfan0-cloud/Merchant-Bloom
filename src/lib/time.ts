/** The business runs on Eastern Time; dates typed into forms are read in this zone. */
export const BUSINESS_TZ = "America/New_York";

/** Wall-clock time in a named zone -> the instant (daylight saving included). */
export function zoned(y: number, mo: number, d: number, h: number, mi: number, tz: string): Date {
  const guess = Date.UTC(y, mo - 1, d, h, mi);
  try {
    const offset = (t: number) => {
      const p = Object.fromEntries(new Intl.DateTimeFormat("en-US", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric" })
        .formatToParts(t).map((x) => [x.type, Number(x.value)]));
      return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute) - t;
    };
    return new Date(guess - offset(guess - offset(guess)));
  } catch { return new Date(guess); }
}

/** <input type="datetime-local"> value -> ISO instant, or null. */
export function localToIso(v: string | null | undefined, tz = BUSINESS_TZ): string | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/.exec(v ?? "");
  return m ? zoned(+m[1], +m[2], +m[3], +m[4], +m[5], tz).toISOString() : null;
}
/** ISO instant -> <input type="datetime-local"> value. */
export function isoToLocal(v: string | null | undefined): string {
  if (!v) return "";
  return new Date(v).toLocaleString("sv-SE", { timeZone: BUSINESS_TZ }).slice(0, 16).replace(" ", "T");
}
/** Today's date in the business zone, optionally shifted by whole days. */
export function today(plus = 0): string {
  const d = new Date().toLocaleDateString("sv-SE", { timeZone: BUSINESS_TZ });
  return plus ? new Date(Date.parse(`${d}T00:00:00Z`) + plus * 86_400_000).toISOString().slice(0, 10) : d;
}
export const thisMonth = (plus = 0) => { const [y, m] = today().split("-").map(Number); return new Date(Date.UTC(y, m - 1 + plus, 1)).toISOString().slice(0, 10); };
