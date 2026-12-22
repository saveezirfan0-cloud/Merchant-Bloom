"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, str } from "@/lib/form";
import { localToIso } from "@/lib/time";

export async function addMeeting(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const starts = localToIso(str(fd, "starts_at"));
  if (!starts) return { error: "Pick a date and time." };
  const bad = badNumber(fd, "minutes"), minutes = num(fd, "minutes") || 30;
  if (bad) return { error: bad };
  const { error } = await (await createClient()).from("meetings").insert({
    title: str(fd, "title", 300), with_name: opt(fd, "with_name", 200), location: opt(fd, "location", 300), starts_at: starts, ends_at: new Date(Date.parse(starts) + minutes * 60_000).toISOString(),
    owner_id: opt(fd, "owner_id") ?? s.userId, merchant_id: opt(fd, "merchant_id"),
  });
  if (error) return { error: error.message };
  revalidate("/meetings", "/my-day");
  return { ok: "Meeting added." };
}

export async function recordOutcome(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const outcome = str(fd, "outcome", 2000), status = str(fd, "status");
  if (outcome.length < 3) return { error: "Write what came out of it." };
  const sb = await createClient();
  const { data, error } = await sb.from("meetings").update({ status, outcome }).eq("id", id).select("id, title, merchant_id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Meeting not found." };
  const next = str(fd, "next", 300);
  if (next.length > 1) await sb.from("tasks").insert({ title: next, assigned_to: s.userId, due_on: opt(fd, "next_due"), merchant_id: data[0].merchant_id, details: `From the meeting "${data[0].title}"` });
  revalidate("/meetings", "/my-day", "/tasks");
  return { ok: "Outcome recorded." };
}
