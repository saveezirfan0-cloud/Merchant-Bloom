"use server";
import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { env } from "@/lib/env";
import { loadSession } from "@/lib/auth";
import { logEvent } from "@/lib/audit";
import { passwordProblem } from "@/lib/password";

export type PwState = { error?: string; ok?: string };
export type EnrollState = { error?: string; factorId?: string; qr?: string; secret?: string };
export type CodeState = { error?: string; ok?: string };

export async function changePassword(_prev: PwState, fd: FormData): Promise<PwState> {
  const s = await loadSession();
  const password = String(fd.get("password") ?? "");
  const confirm = String(fd.get("confirm") ?? "");
  const bad = passwordProblem(password, confirm, s.email);
  if (bad) return { error: bad };
  if (s.needsPasswordChange && !env.hasServiceRoleKey()) return { error: "SUPABASE_SERVICE_ROLE_KEY is not configured on the server." };
  const supabase = await createClient();
  const { error } = await supabase.auth.updateUser({ password });
  if (error) return { error: error.message };
  // Only the server clears the mark, and only after the password really changed.
  if (s.needsPasswordChange) {
    const { error: e } = await createAdminClient().from("profiles").update({ must_change_password: false }).eq("id", s.userId);
    if (e) return { error: "The password was changed, but the page could not go on. Sign in again." };
  }
  await logEvent(supabase, "password_changed");
  revalidatePath("/account");
  if (s.needsPasswordChange) redirect(s.needsMfa ? "/account?required=mfa" : "/dashboard");
  return { ok: "Password updated." };
}

export async function startEnrollment(): Promise<EnrollState> {
  await loadSession();
  const supabase = await createClient();
  // Clear abandoned, unverified factors first (Supabase limits how many can exist).
  const { data: factors } = await supabase.auth.mfa.listFactors();
  for (const f of factors?.all ?? []) {
    if (f.status !== "verified") await supabase.auth.mfa.unenroll({ factorId: f.id });
  }
  const { data, error } = await supabase.auth.mfa.enroll({ factorType: "totp", friendlyName: `Authenticator ${Date.now()}` });
  if (error || !data) return { error: error?.message ?? "Could not start two-factor setup." };
  return { factorId: data.id, qr: data.totp.qr_code, secret: data.totp.secret };
}

async function verify(factorId: string, code: string) {
  const supabase = await createClient();
  const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId, code });
  return { supabase, error };
}

export async function confirmEnrollment(factorId: string, _prev: CodeState, fd: FormData): Promise<CodeState> {
  await loadSession();
  const code = String(fd.get("code") ?? "").replace(/\s/g, "");
  if (!/^\d{6}$/.test(code)) return { error: "Enter the 6-digit code from your authenticator app." };
  const { supabase, error } = await verify(factorId, code);
  if (error) return { error: "That code didn't match. Check the time on your phone and try again." };
  await logEvent(supabase, "mfa_enrolled");
  redirect("/dashboard");
}

export async function verifyCode(_prev: CodeState, fd: FormData): Promise<CodeState> {
  await loadSession();
  const code = String(fd.get("code") ?? "").replace(/\s/g, "");
  if (!/^\d{6}$/.test(code)) return { error: "Enter the 6-digit code from your authenticator app." };
  const supabase = await createClient();
  const { data: factors } = await supabase.auth.mfa.listFactors();
  const factor = factors?.totp.find((f) => f.status === "verified");
  if (!factor) return { error: "No authenticator is set up for this account." };
  const { error } = await verify(factor.id, code);
  if (error) return { error: "That code didn't match. Try the next code." };
  redirect("/dashboard");
}

export async function removeFactor(factorId: string): Promise<void> {
  const s = await loadSession();
  if (s.allMfaRequired || (s.isStaff && s.staffMfaRequired)) redirect("/account?error=mfa_required");
  if (s.aal !== "aal2") redirect("/account?required=mfa");
  const supabase = await createClient();
  await supabase.auth.mfa.unenroll({ factorId });
  await logEvent(supabase, "mfa_removed");
  redirect("/account");
}
