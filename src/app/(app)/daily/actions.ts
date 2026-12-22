"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, opt, revalidate, str } from "@/lib/form";
import { money } from "@/lib/format";

/** One gap, one task with an owner. The title is how the page knows the gap is being worked on. */
export async function gapTask(processorId: string, processor: string, period: string, gap: number, _p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner");
  const sb = await createClient();
  const { data: p } = await sb.from("processors").select("name").eq("id", processorId).maybeSingle();
  if (!p || p.name !== processor) return { error: "Processor not found." };
  const month = new Date(`${period}T00:00:00Z`).toLocaleDateString("en-US", { month: "short", year: "numeric", timeZone: "UTC" });
  const title = `Deposit gap: ${processor} ${month}`;
  const { data: rows } = await sb.rpc("daily_figures", { p_period: period });
  if ((rows as { processor_id: string; task_open: boolean }[] | null)?.find((r) => r.processor_id === processorId)?.task_open) return { error: "A task for this gap is already open." };
  const { data: open } = await sb.from("tasks").select("id").eq("title", title).eq("status", "open").limit(1);
  if (open?.length) return { error: "A task for this gap is already open." };
  const { error } = await sb.from("tasks").insert({ title, details: `Accepted figures and deposits differ by ${money(gap)}. Cause not verified.`, assigned_to: opt(fd, "assigned_to") ?? s.userId, due_on: str(fd, "due_on") || null });
  if (error) return { error: error.message };
  revalidate("/daily", "/tasks", "/my-day");
  return { ok: "Task created." };
}
