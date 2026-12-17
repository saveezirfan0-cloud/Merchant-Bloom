"use server";
import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { toPeriod } from "@/lib/format";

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

export async function unlockPeriod(period: string): Promise<void> {
  await requireRole("owner");
  const supabase = await createClient();
  await supabase.from("period_locks").delete().eq("period", period);
  revalidatePath("/settings");
}
