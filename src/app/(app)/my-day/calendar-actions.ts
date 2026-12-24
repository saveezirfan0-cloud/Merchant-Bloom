"use server";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { allowRate } from "@/lib/audit";
import { type FormState, revalidate, str } from "@/lib/form";
import { createAdminClient } from "@/lib/supabase/admin";
import { createClient } from "@/lib/supabase/server";
import { PROVIDERS, authorizeUrl, calendarReady, newVerifier, revokeAccess, type Provider } from "@/lib/server/calendar";
import { sessionHash } from "@/lib/server/calendar-session";
import { decryptBlob, encryptBlob, newToken, sha256, type VaultBlob } from "@/lib/server/crypto";
import { siteUrl } from "@/lib/server/site";
import { env } from "@/lib/env";
import { syncNow } from "./calendar-sync";

/** Step 1: sends the person to Google or Microsoft. The answer comes back to /api/calendar-sync/callback. */
export async function connectCalendar(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff"), provider = PROVIDERS.find(([p]) => p === str(fd, "provider"))?.[0] as Provider | undefined;
  if (!provider || !calendarReady(provider) || !env.hasServiceRoleKey()) return { error: "This calendar is not set up yet." };
  const sb = await createClient(), session = await sessionHash(sb);
  if (!session) return { error: "Sign in again first." };
  if (!(await allowRate(sb, "calendar_connect", 10, 3600))) return { error: "Too many tries in the last hour." };
  const state = newToken(), verifier = newVerifier();
  const { error } = await createAdminClient().rpc("cal_oauth_start", { p_profile: s.userId, p_session: session, p_state: sha256(state), p_provider: provider, p_verifier: encryptBlob(Buffer.from(verifier)) });
  if (error) return { error: "The calendar could not be connected." };
  redirect(authorizeUrl(provider, `${await siteUrl()}/api/calendar-sync/callback`, state, verifier));
}

export async function disconnectCalendar(_p: FormState): Promise<FormState> {
  const s = await requireRole("owner", "staff"), sb = await createClient();
  const { data: c } = env.hasServiceRoleKey() ? await createAdminClient().from("calendar_connections").select("provider, calendar_tokens(blob)").eq("profile_id", s.userId).neq("status", "disconnected").maybeSingle() : { data: null };
  const { error } = await sb.rpc("disconnect_calendar");
  if (error) return { error: error.message };
  const blob = ([c?.calendar_tokens].flat()[0] as { blob: VaultBlob } | undefined)?.blob;
  try { if (c && blob) await revokeAccess(c.provider as Provider, decryptBlob(blob).toString("utf8")); } catch { /* the token is gone here either way */ }
  revalidate("/my-day", "/meetings");
  return { ok: "Disconnected. What is already in your calendar stays there." };
}

export async function syncCalendarNow(_p: FormState): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  if (!(await allowRate(await createClient(), "calendar_sync", 20, 3600))) return { error: "Synced very often in the last hour. It also happens by itself every few minutes." };
  const r = await syncNow(s.userId);
  revalidate("/my-day", "/meetings");
  return r && "people" in r && r.people ? { ok: "Up to date." } : { error: "Not possible right now. It is tried again by itself." };
}

/** The CRM schedule stays, and the event is put back to it. */
export async function keepCrmTime(item: number, _p: FormState): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const { error } = await (await createClient()).rpc("keep_crm_time", { p_item: item });
  if (error) return { error: error.message };
  await syncNow(s.userId);
  revalidate("/my-day", "/meetings");
  return { ok: "The CRM time stays. Your calendar is put right." };
}
