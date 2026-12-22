import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { syncCalendars } from "@/lib/server/calendar-sync";
import { env } from "@/lib/env";

/** Brings one person's calendar up to date right after they decided something. The five-minute job does it otherwise. */
export async function syncNow(profile: string) {
  if (!env.hasServiceRoleKey()) return null;
  try { return await syncCalendars(createAdminClient(), { profile }); } catch (e) { console.error("Calendar sync:", e instanceof Error ? e.message : e); return null; }
}
