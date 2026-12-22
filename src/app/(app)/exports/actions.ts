"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, revalidate, rpc, str } from "@/lib/form";

export async function askExport(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("staff");
  const reason = str(fd, "reason", 500);
  if (reason.length < 5) return { error: "Say what the file is for." };
  const { error } = await (await createClient()).from("export_requests").insert({ kind: str(fd, "kind"), reason });
  if (error) return { error: error.message };
  revalidate("/exports");
  return { ok: "Asked. You can download once after the owner approves." };
}
export async function decideExport(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const yes = str(fd, "decision") === "approve";
  return rpc("decide_export", { p_id: id, p_approve: yes }, yes ? "Approved for one download within 24 hours." : "Refused.", ["/exports"]);
}
