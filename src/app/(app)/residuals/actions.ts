"use server";
import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { parseMoney } from "@/lib/csv";

export type CorrectionState = { error?: string; ok?: string };

function refresh(lineId?: string) {
  if (lineId) revalidatePath(`/residuals/${lineId}`);
  revalidatePath("/residuals");
  revalidatePath("/approvals");
  revalidatePath("/dashboard");
  revalidatePath("/statements");
}

/**
 * Owner: records the correction directly (the owner is the approver).
 * Staff: submits a proposal; nothing changes until the owner approves it.
 */
export async function addCorrection(lineId: string, _prev: CorrectionState, formData: FormData): Promise<CorrectionState> {
  const s = await requireRole("owner", "staff");
  const amount = parseMoney(formData.get("corrected_amount"));
  const reason = String(formData.get("reason") ?? "").trim().slice(0, 1000);
  if (amount === null || Number.isNaN(amount)) return { error: "Enter a valid corrected amount." };
  if (reason.length < 3) return { error: "A reason is required (at least 3 characters)." };

  const supabase = await createClient();
  if (s.isOwner) {
    // previous_amount, author and timestamp are set by the database, not the browser.
    const { error } = await supabase.from("residual_corrections").insert({
      residual_line_id: lineId, corrected_amount: amount, reason, previous_amount: 0,
    });
    if (error) return { error: error.message };
    refresh(lineId);
    return { ok: "Correction recorded. The original amount is unchanged." };
  }
  const { error } = await supabase.rpc("request_correction", { p_line_id: lineId, p_amount: amount, p_reason: reason });
  if (error) return { error: error.message };
  refresh(lineId);
  return { ok: "Sent to the owner for approval. The current amount and payout don't change until it's approved." };
}

export type DecisionState = { error?: string; ok?: string };

export async function decideCorrection(requestId: number, lineId: string, _prev: DecisionState, formData: FormData): Promise<DecisionState> {
  await requireRole("owner");
  const approve = formData.get("decision") === "approve";
  const note = String(formData.get("note") ?? "").trim().slice(0, 1000);
  if (!approve && note.length < 3) return { error: "Give a reason for rejecting; staff will see it." };
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("decide_correction", { p_request_id: requestId, p_approve: approve, p_note: note || null });
  if (error) return { error: error.message };
  refresh(lineId);
  if (approve && (data as { adjustment_id?: number } | null)?.adjustment_id) {
    return { ok: "Approved. That month is closed, so it stays as paid; the difference is a linked adjustment in the next open month, waiting for your review." };
  }
  return { ok: approve ? "Approved. The correction is now applied." : "Rejected. Nothing was changed." };
}

export async function cancelCorrection(requestId: number, lineId: string): Promise<void> {
  await requireRole("owner", "staff");
  const supabase = await createClient();
  await supabase.rpc("cancel_correction_request", { p_request_id: requestId });
  refresh(lineId);
}
