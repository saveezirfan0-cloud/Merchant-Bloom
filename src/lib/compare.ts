import { cents as r2 } from "@/lib/format";

/**
 * Schedule comparison. Pure arithmetic on the numbers typed in: it runs in the
 * browser, works with the network off, and posts nothing.
 */
export type Band = { upto: number | null; rate: number };
export type Schedule = {
  name: string;
  // null = not entered. It is never read as zero: type 0 when there is no such fee.
  pct: number | null;            // % of volume
  per_item: number | null;       // $ per successful item
  monthly: number | null;        // $ per month
  return_fee: number | null;     // $ per return; null = not in the schedule we hold
  returns_apply: boolean;        // are returns billed under this schedule?
  tier_mode: "none" | "marginal" | "all_volume" | "unconfirmed";
  bands: Band[];                 // per-item bands, when tier_mode is not "none"
  company_share: number | null;  // % of what is left that the company receives
};
export type Volumes = { volume: number; items: number; returns: number; revenue: number };
export type Outcome = { name: string; cost: number | null; margin: number | null; company: number | null; missing: string[]; lines: { label: string; amount: number }[] };

export function bandCost(items: number, mode: "marginal" | "all_volume", bands: Band[]): number | null {
  const b = [...bands].sort((x, y) => (x.upto ?? Infinity) - (y.upto ?? Infinity));
  if (!b.length || b[b.length - 1].upto !== null) return null;
  if (mode === "all_volume") return items * b.find((x) => x.upto === null || items <= x.upto)!.rate;
  let from = 0, sum = 0;
  for (const x of b) { const top = Math.min(items, x.upto ?? Infinity); if (top > from) { sum += (top - from) * x.rate; from = top; } }
  return sum;
}

export function evaluate(s: Schedule, v: Volumes): Outcome {
  const missing: string[] = [], lines: { label: string; amount: number }[] = [];
  const add = (label: string, amount: number) => { if (amount) lines.push({ label, amount: r2(amount) }); };
  if (s.pct === null) missing.push("% of volume is blank"); else add(`${s.pct}% of volume`, v.volume * s.pct / 100);
  if (s.tier_mode === "unconfirmed") missing.push("tier method not confirmed (marginal or all-volume)");
  else if (s.tier_mode !== "none") {
    const c = bandCost(v.items, s.tier_mode, s.bands);
    if (c === null) missing.push("tier bands are incomplete"); else add("Tiered items", c);
  } else if (s.per_item === null) missing.push("$ per item is blank"); else add("Per item", v.items * s.per_item);
  if (s.monthly === null) missing.push("$ per month is blank"); else add("Monthly", s.monthly);
  if (v.returns > 0 && s.returns_apply) {
    if (s.return_fee === null) missing.push("return fee is not in the schedule"); else add(`${v.returns} returns`, v.returns * s.return_fee);
  }
  if (s.company_share === null) missing.push("company share is blank");
  if (missing.length || s.company_share === null) return { name: s.name, cost: null, margin: null, company: null, missing, lines };
  const cost = r2(lines.reduce((a, l) => a + l.amount, 0)), margin = r2(v.revenue - cost);
  return { name: s.name, cost, margin, company: r2(margin * s.company_share / 100), missing, lines };
}

/** No winner is named while any schedule in the comparison is incomplete. */
export function compare(schedules: Schedule[], v: Volumes) {
  const outcomes = schedules.map((s) => evaluate(s, v));
  const complete = outcomes.every((o) => o.company !== null) && outcomes.length > 1;
  const ranked = complete ? [...outcomes].sort((a, b) => b.company! - a.company!) : [];
  return { outcomes, complete, winner: complete && ranked[0].company! > ranked[1].company! ? ranked[0].name : null, lead: complete ? r2(ranked[0].company! - ranked[1].company!) : null };
}

/** Billed amount against what the schedule says it should be. */
export function checkBill(s: Schedule, v: Volumes, billed: number) {
  const o = evaluate(s, v);
  return o.cost === null ? { expected: null, difference: null, missing: o.missing } : { expected: o.cost, difference: r2(billed - o.cost), missing: [] };
}

/** Months until a portfolio pays for itself, on verified income with a transfer right only. */
export function payback(price: number, income: number, attritionPct: number, monthlyCost: number, maxMonths = 240) {
  let left = price, m = income;
  for (let i = 1; i <= maxMonths; i++) { const net = m - monthlyCost; if (net <= 0) return null; left -= net; if (left <= 0) return i; m *= 1 - attritionPct / 100; }
  return null;
}
