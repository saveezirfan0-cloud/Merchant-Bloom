import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { env } from "@/lib/env";
import type { createClient } from "@/lib/supabase/server";

type Client = Pick<Awaited<ReturnType<typeof createClient>>, "rpc">;
export type AuditEvent = "sign_in" | "sign_out" | "export" | "password_changed" | "mfa_enrolled" | "mfa_removed" | "access_denied";

/** Records an event for the signed-in user in the append-only audit log. Written with the service role,
 *  so a login cannot write its own entries. Never throws. */
export async function logEvent(supabase: Client, action: AuditEvent, details: Record<string, unknown> = {}) {
  try {
    const { data: { user } } = await supabase.auth.getUser();
    if (!user) return;
    const { error } = await createAdminClient().rpc("log_event", { p_action: action, p_details: details, p_actor: user.id });
    if (error) console.error("Audit entry not written:", action, error.message);
  } catch (e) {
    console.error("Audit entry not written:", action, e); // auditing must never break the user's action
  }
}

/**
 * Failed sign-ins have no session, so they are written with the service role (if configured).
 * At most 10 per e-mail and 300 in all every 15 minutes: the log keeps everything for good, so nobody may fill it from outside.
 */
export async function logFailedSignIn(email: string, reason: string) {
  if (!env.hasServiceRoleKey()) return;
  try {
    const admin = createAdminClient(), who = email.slice(0, 200);
    if (!(await allowRate(admin, `sign_in_failed:${who}`, 10, 900)) || !(await allowRate(admin, "sign_in_failed", 300, 900))) return;
    await admin.from("audit_log").insert({
      action: "sign_in_failed", table_name: "app", record_id: null, actor_email: who,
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
