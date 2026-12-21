"use server";
import { requireRole } from "@/lib/auth";
import { type FormState, rpc, str } from "@/lib/form";

export async function decideAdjustment(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const approve = str(fd, "decision") === "approve";
  const note = str(fd, "note", 1000) || (approve ? "Reviewed and approved" : "");
  return rpc("decide_adjustment", { p_adjustment_id: id, p_approve: approve, p_note: note },
    approve ? "Adjustment approved for the next statement." : "Adjustment rejected.", ["/approvals", "/money"]);
}
