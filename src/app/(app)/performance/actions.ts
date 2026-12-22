"use server";
import { requirePrivateOwner, requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, revalidate, rpc, str } from "@/lib/form";

/** Says that every direct cost of this partner and month is in the books. Until then profit shows as unknown. */
export async function confirmCosts(partner: string, month: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const sb = await createClient();
  const { error } = fd.get("undo") ? await sb.from("direct_cost_confirmations").delete().eq("iso_partner_id", partner).eq("period", month) : await sb.from("direct_cost_confirmations").insert({ iso_partner_id: partner, period: month, note: str(fd, "note", 300) });
  if (error) return { error: error.message };
  revalidate("/performance");
  return { ok: "Saved." };
}

/** Keeps an estimate as it was shown, with its inputs. The database works it out again; no amount comes from the page. */
export async function saveValuation(q: { asOf: string; months: number; multiple: number; source: string }): Promise<FormState> {
  await requirePrivateOwner();
  return rpc("value_portfolio", { p_as_of: q.asOf, p_months: q.months, p_multiple: q.multiple, p_source: q.source, p_save: true }, "Saved.", ["/performance"]);
}
