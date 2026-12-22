"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, revalidate, str } from "@/lib/form";

/** Says that every direct cost of this partner and month is in the books. Until then profit shows as unknown. */
export async function confirmCosts(partner: string, month: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const sb = await createClient();
  const { error } = fd.get("undo") ? await sb.from("direct_cost_confirmations").delete().eq("iso_partner_id", partner).eq("period", month) : await sb.from("direct_cost_confirmations").insert({ iso_partner_id: partner, period: month, note: str(fd, "note", 300) });
  if (error) return { error: error.message };
  revalidate("/performance");
  return { ok: "Saved." };
}
