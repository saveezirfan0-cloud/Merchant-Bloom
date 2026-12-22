"use server";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { safeNextPath } from "@/lib/safe-redirect";
import { logEvent, logFailedSignIn } from "@/lib/audit";

export type LoginState = { error?: string };

export async function signIn(_prev: LoginState, formData: FormData): Promise<LoginState> {
  const email = String(formData.get("email") ?? "").trim().toLowerCase().slice(0, 200);
  const password = String(formData.get("password") ?? "").slice(0, 200);
  const next = safeNextPath(formData.get("next"));
  if (!email || !password) return { error: "Enter your email and password." };

  const supabase = await createClient();
  const { error } = await supabase.auth.signInWithPassword({ email, password });
  if (error) {
    // Supabase limits sign-in attempts; say so without leaking details. Refused attempts are not logged one by one.
    if (error.status === 429) return { error: "Too many attempts. Wait a few minutes and try again." };
    await logFailedSignIn(email, error.code ?? "invalid_credentials");
    return { error: "Incorrect email or password." };
  }
  await logEvent(supabase, "sign_in");
  redirect(next);
}

export async function signOut() {
  const supabase = await createClient();
  await logEvent(supabase, "sign_out");
  await supabase.auth.signOut();
  redirect("/login");
}
