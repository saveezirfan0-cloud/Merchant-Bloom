"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, rpc, str } from "@/lib/form";

export async function closeFollowUp(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "recovered");
  if (bad) return { error: bad };
  return rpc("close_follow_up", { p_id: id, p_outcome: str(fd, "outcome", 500), p_recovered: num(fd, "recovered") }, "Closed with its outcome.", ["/opportunities"]);
}
export async function saveFollowUpRule(kind: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "after_days", "due_days");
  if (bad) return { error: bad };
  const { data, error } = await (await createClient()).from("follow_up_rules").update({ enabled: fd.get("enabled") === "on", after_days: num(fd, "after_days") ?? 0, due_days: num(fd, "due_days") ?? 1, owner_id: opt(fd, "owner_id"), backup_id: opt(fd, "backup_id") }).eq("kind", kind).select("kind");
  if (error || !data?.length) return { error: error?.message ?? "Not allowed." };
  revalidate("/opportunities");
  return { ok: "Saved." };
}
