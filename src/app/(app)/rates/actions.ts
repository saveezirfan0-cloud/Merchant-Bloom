"use server";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { type FormState, rows, rpc, str } from "@/lib/form";

export async function saveSchedule(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const p = { ...Object.fromEntries(["id", "replaces_id", "program_id", "side", "name", "model", "reference_pct", "effective_from", "source_ref", "source_date"].map((k) => [k, str(fd, k, 300)])), lines: rows(fd, "lines") };
  const r = await rpc("save_rate_schedule", { p }, "Saved.", ["/rates"]);
  if (r.error) return r;
  redirect(`/rates/${r.data}`);
}
export async function approveSchedule(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("approve_rate_schedule", { p_id: id }, "Approved. It can no longer be edited; a change needs a new version.", ["/rates", `/rates/${id}`]);
}
