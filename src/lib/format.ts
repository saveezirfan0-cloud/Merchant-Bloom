const usd = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" });
const usd0 = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD", maximumFractionDigits: 0 });
const num = new Intl.NumberFormat("en-US");

export const money = (v: number | string | null | undefined) => (v === null || v === undefined ? "—" : usd.format(Number(v)));
export const moneyShort = (v: number | string | null | undefined) => (v === null || v === undefined ? "—" : usd0.format(Number(v)));
export const count = (v: number | string | null | undefined) => (v === null || v === undefined ? "—" : num.format(Number(v)));
export const pct = (v: number | string | null | undefined) => (v === null || v === undefined ? "—" : `${Number(v).toFixed(Number(v) % 1 ? 2 : 0)}%`);

/** "2026-11-01" -> "Nov 2026" */
export function periodLabel(period: string | null | undefined) {
  if (!period) return "—";
  const [y, m] = period.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, 1)).toLocaleString("en-US", { month: "short", year: "numeric", timeZone: "UTC" });
}

/** To whole cents, halves away from zero, the way the database rounds: 1.005 -> 1.01. */
export const cents = (n: number) => (Math.sign(n) * Math.round(Number((Math.abs(n) * 100).toPrecision(15)))) / 100 || 0;

/** "2026-11", "202611" or "2026-11-01" -> "2026-11-01"; anything else -> null */
export function toPeriod(value: string | null | undefined): string | null {
  if (!value) return null;
  const m = /^(\d{4})(?:-(\d{2})|(\d{2})$)/.exec(value.trim());
  const month = m?.[2] ?? m?.[3];
  if (!m || Number(month) < 1 || Number(month) > 12) return null;
  return `${m[1]}-${month}-01`;
}

export function dateTime(v: string | null | undefined) {
  if (!v) return "—";
  return new Date(v).toLocaleString("en-US", { dateStyle: "medium", timeStyle: "short", timeZone: "America/New_York" }) + " ET";
}

export function dateOnly(v: string | null | undefined) {
  if (!v) return "—";
  const [y, m, d] = v.slice(0, 10).split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d)).toLocaleDateString("en-US", { dateStyle: "medium", timeZone: "UTC" });
}

export const roleLabel: Record<string, string> = { owner: "Owner", staff: "Staff editor", iso: "ISO partner (read-only)", referral: "Referral partner", cpa: "CPA (export only)", merchant: "Merchant" };

export const stageLabel: Record<string, string> = {
  lead: "Lead", qualified: "Qualified", documents_pending: "Documents pending", submitted: "Submitted", approved: "Approved",
  installed: "Installed", first_settled_sale: "First settled sale", first_matched_residual: "First matched residual",
  on_hold: "On hold", declined: "Declined", withdrawn: "Withdrawn", closed: "Closed",
};

export const exceptionLabel: Record<string, string> = {
  unknown_account: "Unknown account", ambiguous_account: "Ambiguous account", missing_assignment: "Missing assignment",
  zero_split: "Zero split", missing_row: "Missing row", ambiguous_change: "Changed amount (no line ID)",
  missing_expected_mid: "Expected MID missing", layout_change: "File layout changed", partial_month: "Partial-month rule",
  fixed_shortfall: "Fixed payment above the line amount", missing_terms: "Referral terms missing",
};

/** snake_case -> "Snake case" */
export const words = (v: string | null | undefined) => (v ? v[0].toUpperCase() + v.slice(1).replace(/_/g, " ") : "—");
