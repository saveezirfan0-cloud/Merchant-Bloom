"use server";
import { logDenied, requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, num, opt, revalidate, rpc, str } from "@/lib/form";
import { localToIso } from "@/lib/time";

const repeatsWithoutDate = (fd: FormData) => !["", "none"].includes(str(fd, "recurrence")) && !opt(fd, "due_on") && !opt(fd, "due_at");
const NEEDS_DATE = { error: "A repeating task needs a due date." };

export async function createTask(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const title = str(fd, "title", 300);
  if (title.length < 2) return { error: "Describe the task." };
  if (repeatsWithoutDate(fd)) return NEEDS_DATE;
  const sanitized = fd.get("sanitized") === "on";
  const supabase = await createClient();
  const { error } = await supabase.from("tasks").insert({
    title, details: opt(fd, "details", 2000), assigned_to: opt(fd, "assigned_to") ?? s.userId, backup_to: opt(fd, "backup_to"),
    due_on: opt(fd, "due_on"), due_at: localToIso(opt(fd, "due_at")), recurrence: str(fd, "recurrence") || "none", lead_id: sanitized ? null : opt(fd, "lead_id"), merchant_id: sanitized ? null : opt(fd, "merchant_id"),
    sanitized, program_id: sanitized ? opt(fd, "program_id") : null, priority: str(fd, "priority") || "normal", remind_minutes: num(fd, "remind_minutes"),
  });
  if (error) return { error: error.message };
  revalidate("/tasks", "/leads", "/my-day");
  return { ok: "Task added." };
}

export async function setTaskStatus(id: string, status: "open" | "done" | "cancelled", _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  const supabase = await createClient();
  const { data, error } = await supabase.from("tasks").update({ status }).eq("id", id).select("id");
  if (error) return { error: error.message };
  if (!data?.length) { await logDenied("task not found or not permitted"); return { error: "Task not found." }; }
  revalidate("/tasks", "/my-day", `/tasks/${id}`);
  return { ok: status === "done" ? "Done." : "Updated." };
}

/** Deadline, priority, reminder and repeats. The database lets only the assigner or the designated owner change an assignment. */
export async function changeTask(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  if (repeatsWithoutDate(fd)) return NEEDS_DATE;
  const at = localToIso(opt(fd, "due_at"));
  const { data, error } = await (await createClient()).from("tasks").update({ ...(at ? { due_at: at, due_tz: "America/New_York" } : { due_at: null, due_on: opt(fd, "due_on") }),
    priority: str(fd, "priority") || "normal", remind_minutes: num(fd, "remind_minutes"), recurrence: str(fd, "recurrence") || "none" }).eq("id", id).select("id");
  if (error) return { error: error.message };
  if (!data?.length) { await logDenied("task not found or not permitted"); return { error: "Task not found." }; }
  revalidate("/tasks", "/my-day", `/tasks/${id}`);
  return { ok: "Changed." };
}

/** The person assigned: acknowledge, start, hand in. */
export async function taskStep(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const step = str(fd, "step");
  return rpc("task_step", { p_id: id, p_step: step, p_note: opt(fd, "note") }, step === "submitted" ? "Sent for acceptance." : "Updated.", [`/tasks/${id}`, "/tasks", "/my-day"]);
}
/** The person who assigned it, or the designated owner: accept, send back, reopen. */
export async function decideTask(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("decide_task", { p_id: id, p_decision: str(fd, "decision"), p_note: opt(fd, "note") }, "Recorded.", [`/tasks/${id}`, "/tasks", "/my-day"]);
}
export async function requestChange(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("request_task_change", { p_id: id, p_kind: str(fd, "kind"), p_reason: str(fd, "reason", 500), p_due: localToIso(opt(fd, "due")), p_to: opt(fd, "to") }, "Asked. The deadline stays as it is until someone decides.", [`/tasks/${id}`]);
}
export async function decideRequest(id: number, taskId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("decide_task_request", { p_id: id, p_approve: str(fd, "decision") === "approve", p_note: opt(fd, "note") }, (d) => (d === "stale" ? "The task changed after this was asked, so it was closed without a change." : `Request ${d}.`), [`/tasks/${taskId}`, "/tasks"]);
}
