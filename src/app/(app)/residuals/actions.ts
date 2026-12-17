"use server";
import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { parseMoney } from "@/lib/csv";

export type CorrectionState = { error?: string; ok?: string };

export async function addCorrection(lineId: string, _prev: CorrectionState, formData: FormData): Promise<CorrectionState> {
  await requireRole("owner", "staff");
  const amount = parseMoney(formData.get("corrected_amount"));
  const reason = String(formData.get("reason") ?? "").trim();
  if (amount === null || Number.isNaN(amount)) return { error: "Enter a valid corrected amount." };
  if (reason.length < 3) return { error: "A reason is required (at least 3 characters)." };

  const supabase = await createClient();
  // previous_amount, author and timestamp are set by the database, not the browser.
  const { error } = await supabase.from("residual_corrections").insert({
    residual_line_id: lineId, corrected_amount: amount, reason, previous_amount: 0,
  });
  if (error) return { error: error.message };
  revalidatePath(`/residuals/${lineId}`);
  revalidatePath("/residuals");
  return { ok: "Correction recorded. The original amount is unchanged." };
}
