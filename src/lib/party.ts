/** "lead:<id>", "merchant:<id>", "iso:<id>" or "referral:<id>" -> the arguments the database functions take. */
export type Party = { lead_id: string | null; merchant_id: string | null; payee_kind: "iso" | "referral" | null; payee_id: string | null };
export function parseParty(v: string | null | undefined): Party | null {
  const m = /^(lead|merchant|iso|referral):([0-9a-f-]{36})$/i.exec(v ?? "");
  if (!m) return null;
  const [, kind, id] = m;
  return { lead_id: kind === "lead" ? id : null, merchant_id: kind === "merchant" ? id : null, payee_kind: kind === "iso" || kind === "referral" ? kind : null, payee_id: kind === "iso" || kind === "referral" ? id : null };
}
