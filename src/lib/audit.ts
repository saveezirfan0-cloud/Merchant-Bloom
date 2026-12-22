import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { env } from "@/lib/env";
import type { createClient } from "@/lib/supabase/server";

type Client = Awaited<ReturnType<typeof createClient>>;
export type AuditEvent = "sign_in" | "sign_out" | "export" | "password_changed" | "mfa_enrolled" | "mfa_removed" | "access_denied";

/** Records an event for the signed-in user in the append-only audit log. Never throws. */
export async function logEvent(supabase: Client, action: AuditEvent, details: Record<string, unknown> = {}) {
  try {
    await supabase.rpc("log_event", { p_action: action, p_details: details });
  } catch {
    /* auditing must never break the user's action */
  }
}

/** Failed sign-ins have no session, so they are written with the service role (if configured). */
export async function logFailedSignIn(email: string, reason: string) {
  if (!env.hasServiceRoleKey()) return;
  try {
    await createAdminClient().from("audit_log").insert({
      action: "sign_in_failed", table_name: "app", record_id: null, actor_email: email.slice(0, 200),
      new_data: { reason },
    });
  } catch {
    /* ignore */
  }
}

/** Database-backed rate limit for the signed-in user. Fails open only if the check itself errors. */
export async function allowRate(supabase: Client, action: string, max: number, windowSeconds: number) {
  const { data, error } = await supabase.rpc("rate_limit", { p_action: action, p_max: max, p_window_seconds: windowSeconds });
  if (error) return true;
  return data === true;
}
