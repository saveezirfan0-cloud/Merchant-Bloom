"use server";
import { siteUrl } from "@/lib/server/site";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, rpc, str } from "@/lib/form";
import { calendarUrl, parseIcs } from "@/lib/server/ics";
import { newToken, sha256 } from "@/lib/server/crypto";
import { transcribe, transcribeReady } from "@/lib/server/ai";
import { allowRate } from "@/lib/audit";
import { ZONES, proposeTask } from "@/lib/voice";
import { localToIso } from "@/lib/time";
import { accountOptions, team } from "@/lib/people";

export async function readAlert(id: number): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("mark_alert_read", { p_id: id }, "Read.", ["/my-day"]);
}

export async function savePrefs(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const bad = badNumber(fd, "morning_hour", "evening_hour", "days_ahead");
  if (bad) return { error: bad };
  const { error } = await (await createClient()).from("reminder_prefs").upsert({
    profile_id: s.userId, morning_agenda: fd.get("morning_agenda") === "on", end_of_day: fd.get("end_of_day") === "on",
    morning_hour: num(fd, "morning_hour") ?? 8, evening_hour: num(fd, "evening_hour") ?? 18, timezone: str(fd, "timezone", 60) || "America/New_York", days_ahead: num(fd, "days_ahead") ?? 1,
  });
  if (error) return { error: error.message };
  revalidate("/my-day");
  return { ok: "Reminders saved." };
}

/** A private subscription address. Only its hash is stored, so it is shown once. */
export async function newFeed(_p: FormState): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const token = newToken();
  const { error } = await (await createClient()).from("calendar_links").upsert({ profile_id: s.userId, feed_hash: sha256(token) });
  if (error) return { error: error.message };
  return { ok: `Your calendar address (shown once): ${await siteUrl()}/api/calendar/${token}` };
}

export async function linkCalendar(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const raw = str(fd, "import_url", 1000);
  const url = raw ? calendarUrl(raw) : null;
  if (raw && !url) return { error: "Use the secret iCal address from Google Calendar or Outlook." };
  const sb = await createClient();
  const { error } = await sb.from("calendar_links").upsert({ profile_id: s.userId, import_url: url, last_error: null });
  if (error) return { error: error.message };
  revalidate("/my-day");
  return url ? syncCalendar({}) : { ok: "Calendar disconnected." };
}

export async function syncCalendar(_p: FormState): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const sb = await createClient();
  const { data } = await sb.from("calendar_links").select("import_url").maybeSingle();
  const url = data?.import_url ? calendarUrl(data.import_url) : null;
  if (!url) return { error: "No calendar is connected." };
  try {
    const r = await fetch(url, { signal: AbortSignal.timeout(15_000), redirect: "error", cache: "no-store" });
    if (!r.ok) throw new Error(`The calendar answered ${r.status}.`);
    const text = await r.text();
    if (text.length > 5_000_000) throw new Error("The calendar is too large.");
    const { events, skipped } = parseIcs(text, new Date(Date.now() - 86_400_000), new Date(Date.now() + 60 * 86_400_000));
    if (events.length) {
      const { error } = await sb.from("meetings").upsert(events.map((e) => ({ external_id: `ics:${sha256(`${s.userId}|${e.uid}`).slice(0, 40)}`, title: e.title, location: e.location, starts_at: e.start.toISOString(), ends_at: e.end.toISOString(), owner_id: s.userId })), { onConflict: "external_id" });
      if (error) throw new Error(error.message);
    }
    await sb.from("calendar_links").update({ last_sync_at: new Date().toISOString(), last_error: null }).eq("profile_id", s.userId);
    revalidate("/my-day", "/meetings");
    return { ok: `${events.length} meeting(s) read.${skipped ? ` ${skipped} repeating series skipped.` : ""}` };
  } catch (e) {
    const msg = e instanceof Error ? e.message : "Could not read the calendar.";
    await sb.from("calendar_links").update({ last_error: msg.slice(0, 300) }).eq("profile_id", s.userId);
    return { error: msg };
  }
}

/** Voice note step 1: words -> proposed task. Nothing is created yet and the recording is not kept. */
export async function proposeVoice(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const sb = await createClient();
  let text = str(fd, "transcript", 4000);
  const audio = fd.get("audio");
  if (audio instanceof File && audio.size > 0) {
    if (!transcribeReady()) return { error: "Transcription is not connected. Type the note, or use your keyboard's microphone." };
    if (audio.size > 8_000_000) return { error: "Keep recordings under about five minutes." };
    if (!(await allowRate(sb, "transcribe", 20, 3600))) return { error: "Too many recordings in the last hour." };
    try { text = await transcribe(audio); } catch (e) { return { error: e instanceof Error ? e.message : "Transcription failed." }; }
  }
  if (text.length < 3) return { error: "Say or type the note first." };
  const [people, accounts] = await Promise.all([team(), accountOptions()]);
  const { error } = await sb.from("voice_notes").insert({ profile_id: s.userId, transcript: text, proposed: proposeTask(text, new Date(), people.options, accounts) });
  if (error) return { error: error.message };
  revalidate("/my-day");
  return { ok: "Check the proposed task below, then confirm it." };
}

export async function confirmVoice(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const sb = await createClient();
  if (fd.get("decision") === "discard") {
    await sb.from("voice_notes").update({ status: "discarded" }).eq("id", id).eq("status", "proposed");
    revalidate("/my-day");
    return { ok: "Discarded." };
  }
  const title = str(fd, "title", 300);
  if (title.length < 2) return { error: "Give the task a title." };
  const who = str(fd, "assigned_to"), date = opt(fd, "due_on"), time = opt(fd, "due_time"), tz = ZONES.find(([z]) => z === str(fd, "tz"))?.[0] ?? ZONES[0][0], account = opt(fd, "merchant_id");
  if (!who) return { error: "Choose who this is for." };
  if (account === "?") return { error: "Choose the account, or None." };
  if (time && !date) return { error: "Give the day as well." };
  // Claim the note first, so confirming twice cannot make two tasks.
  const { data: claimed } = await sb.from("voice_notes").update({ status: "accepted" }).eq("id", id).eq("status", "proposed").select("id");
  if (!claimed?.length) return { error: "This note was already handled." };
  const { data, error } = await sb.from("tasks").insert({ title, details: opt(fd, "details", 2000), due_on: date, ...(time ? { due_at: localToIso(`${date}T${time}`, tz), due_tz: tz } : {}), recurrence: str(fd, "recurrence") || "none", assigned_to: who, merchant_id: account }).select("id").single();
  if (error) { await sb.from("voice_notes").update({ status: "proposed" }).eq("id", id); return { error: error.message }; }
  await sb.from("voice_notes").update({ task_id: data.id }).eq("id", id);
  revalidate("/my-day", "/tasks");
  return { ok: "Task created." };
}
