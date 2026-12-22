"use server";
import { logDenied, requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, str } from "@/lib/form";
import { localToIso } from "@/lib/time";
import { syncNow } from "../my-day/calendar-sync";
import type { Conflict } from "../my-day/CalendarConflicts";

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
  if (!data?.length) { await logDenied("meeting not found or not permitted"); return { error: "Meeting not found." }; }
  const next = str(fd, "next", 300);
  if (next.length > 1) await sb.from("tasks").insert({ title: next, assigned_to: s.userId, due_on: opt(fd, "next_due"), merchant_id: data[0].merchant_id, details: `From the meeting "${data[0].title}"` });
  revalidate("/meetings", "/my-day", "/tasks");
  return { ok: "Outcome recorded." };
}

/** A new time for a meeting that has not been held. The first time and the reason are kept, and reminders for the old time stop. */
export async function moveMeeting(id: string, minutes: number, _p: FormState, fd: FormData): Promise<FormState> {
  return moveTo(id, localToIso(str(fd, "starts_at")), minutes, str(fd, "reason", 500));
}
async function moveTo(id: string, starts: string | null, minutes: number, reason: string): Promise<FormState> {
  await requireRole("owner", "staff");
  if (!starts || Date.parse(starts) < Date.now()) return { error: "Pick a time that is still to come." };
  if (reason.length < 3) return { error: "Say why the meeting is moved." };
  const { data, error } = await (await createClient()).from("meetings").update({ starts_at: starts, ends_at: new Date(Date.parse(starts) + minutes * 60_000).toISOString(), change_reason: reason }).eq("id", id).eq("status", "scheduled").select("id");
  if (error) return { error: error.message };
  if (!data?.length) { await logDenied("meeting not found or not permitted"); return { error: "Meeting not found." }; }
  revalidate("/meetings", "/my-day");
  return { ok: "Moved." };
}

/** The person moved the event in their own calendar and wants the CRM meeting there too. */
export async function takeCalendarTime(item: number, _p: FormState): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const { data } = await (await createClient()).rpc("calendar_conflicts");
  const c = ((data ?? []) as Conflict[]).find((x) => x.item === item);
  if (!c?.movable) return { error: "This was already handled, or that time has passed." };
  const r = await moveTo(c.record_id, c.cal_start, (Date.parse(c.cal_end!) - Date.parse(c.cal_start!)) / 60_000, "Moved in the calendar");
  if (r.ok) await syncNow(s.userId);
  return r;
}

export async function cancelMeeting(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  fd.set("status", "cancelled");
  return recordOutcome(id, {}, fd);
}
