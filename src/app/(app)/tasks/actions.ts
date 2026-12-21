"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, opt, revalidate, str } from "@/lib/form";

export async function createTask(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const title = str(fd, "title", 300);
  if (title.length < 2) return { error: "Describe the task." };
  const sanitized = fd.get("sanitized") === "on";
  const supabase = await createClient();
  const { error } = await supabase.from("tasks").insert({
    title, details: opt(fd, "details", 2000), assigned_to: opt(fd, "assigned_to") ?? s.userId, backup_to: opt(fd, "backup_to"),
    due_on: opt(fd, "due_on"), recurrence: str(fd, "recurrence") || "none", lead_id: sanitized ? null : opt(fd, "lead_id"), merchant_id: sanitized ? null : opt(fd, "merchant_id"),
    sanitized, program_id: sanitized ? opt(fd, "program_id") : null,
  });
  if (error) return { error: error.message };
  revalidate("/tasks", "/leads");
  return { ok: "Task added." };
}

export async function setTaskStatus(id: string, status: "open" | "done" | "cancelled", _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  const supabase = await createClient();
  const { data, error } = await supabase.from("tasks").update({ status }).eq("id", id).select("id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Task not found." };
  revalidate("/tasks", "/my-day");
  return { ok: status === "done" ? "Done." : "Updated." };
}
