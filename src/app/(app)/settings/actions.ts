"use server";
import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { toPeriod } from "@/lib/format";
import { type FormState, badNumber, num, opt } from "@/lib/form";

export type SettingsState = { error?: string; ok?: string };

export async function setMfaPolicy(_prev: SettingsState, fd: FormData): Promise<SettingsState> {
  const s = await requireRole("owner");
  const policy = String(fd.get("policy") ?? "off");
  if (!["off", "staff", "all"].includes(policy)) return { error: "Choose a policy." };
  if (policy !== "off" && s.aal !== "aal2") {
    return { error: "Turn on two-factor for your own account first (Your account → Two-factor), then verify a code." };
  }
  const supabase = await createClient();
  const { data, error } = await supabase.from("app_settings")
    .update({ require_staff_mfa: policy !== "off", require_mfa_all: policy === "all" }).eq("id", true).select("id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Not permitted" };
  revalidatePath("/settings");
  return {
    ok: policy === "all" ? "Two-factor is now required for every account, ISO partners included."
      : policy === "staff" ? "Two-factor is now required for owner and staff accounts." : "Two-factor is now optional.",
  };
}

export async function lockPeriod(_prev: SettingsState, fd: FormData): Promise<SettingsState> {
  await requireRole("owner");
  const period = toPeriod(String(fd.get("period") ?? ""));
  const note = String(fd.get("note") ?? "").trim().slice(0, 300) || null;
  if (!period) return { error: "Choose a month." };
  const supabase = await createClient();
  const { error } = await supabase.from("period_locks").insert({ period, note });
  if (error) return { error: error.code === "23505" ? "That month is already closed." : error.message };
  revalidatePath("/settings");
  return { ok: "Month closed. Imports, corrections and voids for it are now refused." };
}

export async function saveOps(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "ai_monthly_cap_usd", "ai_max_data_age_days", "mailbox_poll_minutes", "case_default_hours", "meeting_grace_minutes");
  if (bad) return { error: bad };
  const row = { ai_enabled: fd.get("ai_enabled") === "on", ai_monthly_cap_usd: num(fd, "ai_monthly_cap_usd") ?? 0, ai_max_data_age_days: num(fd, "ai_max_data_age_days"), mailbox_poll_minutes: num(fd, "mailbox_poll_minutes"), case_default_hours: num(fd, "case_default_hours"),
    case_owner: opt(fd, "case_owner"), backup_person: opt(fd, "backup_person"), backup_expected: fd.get("backup_expected") === "on",
    meeting_grace_minutes: num(fd, "meeting_grace_minutes") ?? 15, alert_email: fd.get("alert_email") === "on" };
  const { data, error } = await (await createClient()).from("ops_settings").update(row).eq("id", true).select("id");
  if (error || !data?.length) return { error: error?.message ?? "Not permitted" };
  revalidatePath("/settings");
  return { ok: "Saved." };
}

export async function unlockPeriod(period: string): Promise<void> {
  await requireRole("owner");
  const supabase = await createClient();
  await supabase.from("period_locks").delete().eq("period", period);
  revalidatePath("/settings");
}
