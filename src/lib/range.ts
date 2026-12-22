import { thisMonth, today } from "@/lib/time";
/** ?from=YYYY-MM&to=YYYY-MM -> whole months, at most two years. Defaults to the last six. */
export function monthRange(sp: { from?: string; to?: string }) {
  const ok = (v?: string) => /^\d{4}-(0[1-9]|1[0-2])$/.test(v ?? "");
  let from = ok(sp.from) ? `${sp.from}-01` : thisMonth(-5); const toM = ok(sp.to) ? `${sp.to}-01` : thisMonth();
  if (from > toM) from = toM;
  const [y, m] = toM.split("-").map(Number), floor = new Date(Date.UTC(y - 2, m, 1)).toISOString().slice(0, 10);
  if (from < floor) from = floor;
  return { from, to: new Date(Date.UTC(y, m, 0)).toISOString().slice(0, 10), fromM: from.slice(0, 7), toM: toM.slice(0, 7), today: today() };
}
