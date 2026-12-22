import "server-only";
import { createServerClient } from "@supabase/ssr";
import { cookies, headers } from "next/headers";
import { env } from "@/lib/env";
import { createAdminClient } from "@/lib/supabase/admin";
import { watched, type Refusal } from "@/lib/refusals";

/** Written by the server: a login cannot write its own entries. */
async function recordRefusal(actor: string, refusal: Refusal) {
  const { error } = await createAdminClient().rpc("log_event", { p_action: "access_denied", p_details: refusal, p_actor: actor });
  if (error) console.error("Audit entry not written: access_denied", error.message);
}

/**
 * Supabase client bound to the signed-in user's session.
 * Every query runs under that user's Row Level Security policies, so an ISO
 * partner can never read another partner's data — whatever URL they open.
 */
export async function createClient() {
  const cookieStore = await cookies(), route = (await headers()).get("x-path") ?? "unknown";
  return createServerClient(env.supabaseUrl(), env.supabaseAnonKey(), {
    // The database notes this page in the history of a task.
    global: { headers: { "x-route": route }, fetch: watched(route, recordRefusal) },
    cookies: {
      getAll: () => cookieStore.getAll(),
      setAll: (toSet) => {
        try {
          toSet.forEach(({ name, value, options }) => cookieStore.set(name, value, options));
        } catch {
          // Called from a Server Component: middleware refreshes the session instead.
        }
      },
    },
  });
}
