"use server";
import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { env } from "@/lib/env";
import { type FormState, opt, rpc, str } from "@/lib/form";
import { ACTIONS, MODULES } from "@/lib/lists";
import { newToken, sha256 } from "@/lib/server/crypto";
import { siteUrl } from "@/lib/server/site";
import { localToIso } from "@/lib/time";

export type UserState = { error?: string; ok?: string };
const ROLES = ["owner", "staff", "iso", "referral", "cpa", "merchant"] as const;

const LINKED: string[] = ["iso", "referral", "merchant"];

function links(role: string, partnerId: string | null) {
  return { iso_partner_id: role === "iso" ? partnerId : null, referral_partner_id: role === "referral" ? partnerId : null, merchant_id: role === "merchant" ? partnerId : null };
}

export async function createUser(_prev: UserState, fd: FormData): Promise<UserState> {
  await requireRole("owner");
  if (!env.hasServiceRoleKey()) return { error: "SUPABASE_SERVICE_ROLE_KEY is not configured on the server." };
  const email = String(fd.get("email") ?? "").trim().toLowerCase();
  const full_name = String(fd.get("full_name") ?? "").trim() || null;
  const role = String(fd.get("role") ?? "") as (typeof ROLES)[number];
  const partner_id = String(fd.get("partner_id") ?? "") || null;
  const password = String(fd.get("password") ?? "");
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return { error: "Enter a valid email." };
  if (!ROLES.includes(role)) return { error: "Choose a role." };
  if (LINKED.includes(role) && !partner_id) return { error: role === "merchant" ? "Choose the merchant this login belongs to." : "Partner users must be linked to a partner." };
  if (password.length < 12) return { error: "Temporary password must be at least 12 characters." };

  const admin = createAdminClient();
  const { data, error } = await admin.auth.admin.createUser({ email, password, email_confirm: true, app_metadata: { role, full_name } });
  if (error) return { error: error.message };
  // Profile row is created by the database trigger; set the authoritative values.
  const { error: pErr } = await admin.from("profiles").upsert({
    id: data.user.id, email, full_name, role, ...links(role, partner_id), active: true,
    must_change_password: true,
  });
  if (pErr) return { error: pErr.message };
  revalidatePath("/users");
  return { ok: `Created ${email}. Share the temporary password with them securely.` };
}

export async function updateAccess(userId: string, _prev: UserState, fd: FormData): Promise<UserState> {
  const s = await requireRole("owner");
  const role = String(fd.get("role") ?? "") as (typeof ROLES)[number];
  const partner_id = String(fd.get("partner_id") ?? "") || null;
  const active = fd.get("active") === "on";
  if (!ROLES.includes(role)) return { error: "Invalid role" };
  if (LINKED.includes(role) && !partner_id) return { error: role === "merchant" ? "Pick a merchant" : "Pick a partner" };
  if (userId === s.userId && (role !== "owner" || !active)) return { error: "You can't remove your own owner access" };

  const supabase = await createClient();
  const { data, error } = await supabase.from("profiles")
    .update({ role, ...links(role, partner_id), active }).eq("id", userId).select("id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Not permitted" };

  // Deactivating also ends the person's sessions: a banned user can't refresh
  // their token or sign in again. Reactivating lifts the ban.
  let note = "";
  if (env.hasServiceRoleKey()) {
    const admin = createAdminClient();
    const { error: banErr } = await admin.auth.admin.updateUserById(userId, { ban_duration: active ? "none" : "876000h" });
    if (banErr) note = ` (sign-in block not updated: ${banErr.message})`;
  } else if (!active) {
    note = " (add SUPABASE_SERVICE_ROLE_KEY so deactivation also signs them out everywhere)";
  }
  revalidatePath("/users");
  return { ok: `Saved${note}` };
}

/** One step: work handed over, access and sessions ended, sign-in blocked. The database part is all or nothing. */
export async function offboard(_prev: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const id = str(fd, "profile_id");
  let warn = "";
  const r = await rpc("offboard_user", { p_profile_id: id, p_backup: opt(fd, "backup"), p_reason: str(fd, "reason", 300) }, (d) => {
    const x = d as { work: Record<string, number>; program_grants: number; mailboxes: number };
    const moved = Object.values(x.work ?? {}).reduce((a, n) => a + (typeof n === "number" ? n : 0), 0);
    return `Access removed. ${moved} open item(s) handed over, ${x.program_grants} program grant(s) and ${x.mailboxes} mailbox(es) revoked.`;
  }, ["/users", "/overview", "/continuity"]);
  if (r.error) return r;
  if (env.hasServiceRoleKey()) {
    const { error } = await createAdminClient().auth.admin.updateUserById(id, { ban_duration: "876000h" });
    if (error) warn = ` The sign-in block was not set (${error.message}); the login still sees nothing.`;
  }
  return { ok: `${r.ok}${warn}` };
}

const HOURS = { invite: 72, reset: 2 } as const;
/** A one-time link. Only its fingerprint is stored, so it is shown once; the owner passes it on. */
async function issueLink(kind: "invite" | "reset", email: string, profileId: string): Promise<FormState> {
  const sb = await createClient(), token = newToken();
  await sb.from("invitations").update({ revoked_at: new Date().toISOString() }).eq("profile_id", profileId).is("used_at", null).is("revoked_at", null);
  const { error } = await sb.from("invitations").insert({ kind, email, profile_id: profileId, token_hash: sha256(token), expires_at: new Date(Date.now() + HOURS[kind] * 3_600_000).toISOString() });
  if (error) return { error: error.message };
  return { ok: `Pass this link to ${email} yourself. It works once, for ${HOURS[kind]} hours, and is shown only now: ${await siteUrl()}/welcome/${token}` };
}
export async function invite(_prev: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  if (!env.hasServiceRoleKey()) return { error: "SUPABASE_SERVICE_ROLE_KEY is not configured on the server." };
  const email = str(fd, "email", 200).toLowerCase(), full_name = opt(fd, "full_name", 160), role = str(fd, "role");
  const [k, partner] = role.includes(":") ? role.split(":") : [role, null];
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return { error: "Enter a valid email." };
  if (!ROLES.includes(k as (typeof ROLES)[number]) || (LINKED.includes(k) && !partner)) return { error: "Choose what this person is." };
  const admin = createAdminClient();
  // No one knows this first password; the person sets their own through the link.
  const { data, error } = await admin.auth.admin.createUser({ email, password: newToken(), email_confirm: true, app_metadata: { role: k, full_name } });
  if (error) return { error: /already/i.test(error.message) ? "This email already has a login. Open it and send a reset link instead." : error.message };
  const { error: e } = await admin.from("profiles").upsert({ id: data.user.id, email, full_name, role: k, ...links(k, partner), active: true, must_change_password: true });
  if (e) return { error: e.message };
  if (k === "staff") {
    const g = await rpc("set_module_grants", { p_profile: data.user.id, p_grants: grantsFrom(fd), p_reason: "Invitation", p_expires: null }, "ok");
    if (g.error) return { error: `The login was created but has no permissions yet: ${g.error}` };
  }
  revalidatePath("/users");
  return issueLink("invite", email, data.user.id);
}
export async function resetLink(id: string, _p: FormState): Promise<FormState> {
  const s = await requireRole("owner");
  const { data } = await (await createClient()).from("profiles").select("email, active, is_designated_owner").eq("id", id).maybeSingle();
  if (!data?.active) return { error: "This login is not active." };
  // The database refuses it too.
  if (data.is_designated_owner && !s.profile.is_designated_owner) return { error: "Only the designated owner can reset this login." };
  const r = await issueLink("reset", data.email, id);
  revalidatePath(`/users/${id}`);
  return r;
}
export async function revokeLink(id: string, userId: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  const { error } = await (await createClient()).from("invitations").update({ revoked_at: new Date().toISOString() }).eq("id", id).is("used_at", null);
  if (error) return { error: error.message };
  revalidatePath(`/users/${userId}`);
  return { ok: "Link cancelled." };
}
export async function endSessions(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("end_sessions", { p_profile: id, p_reason: str(fd, "reason", 300) }, "Signed out everywhere. They can sign in again with their password.", [`/users/${id}`]);
}
function grantsFrom(fd: FormData) {
  const out: Record<string, string[]> = {};
  for (const v of fd.getAll("grant").map(String)) { const [m, a] = v.split(":"); if ((MODULES as readonly string[]).includes(m) && (ACTIONS as readonly string[]).includes(a)) (out[m] ??= []).push(a); }
  return out;
}
export async function saveGrants(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const until = opt(fd, "expires");
  return rpc("set_module_grants", { p_profile: id, p_grants: grantsFrom(fd), p_reason: str(fd, "reason", 300), p_expires: until ? localToIso(`${until}T23:59`) : null }, (d) => { const x = d as { added: number; removed: number }; return `Saved. ${x.added} permission(s) given, ${x.removed} removed. It applies to their next click.`; }, [`/users/${id}`]);
}
export async function saveStaffRecord(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const { error } = await (await createClient()).from("staff_records").upsert({ profile_id: id, department_id: opt(fd, "department_id"), job_title: opt(fd, "job_title", 120), manager_id: opt(fd, "manager_id"), updated_at: new Date().toISOString() });
  if (error) return { error: error.message };
  revalidatePath(`/users/${id}`);
  return { ok: "Saved." };
}
export async function reassignWork(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("reassign_work", { p_from: id, p_to: opt(fd, "to"), p_reason: str(fd, "reason", 300) }, "Open work handed over. Deadlines did not change.", [`/users/${id}`, "/tasks", "/cases", "/leads"]);
}
export async function addDepartment(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const { error } = await (await createClient()).from("departments").insert({ name: str(fd, "name", 80) });
  if (error) return { error: error.code === "23505" ? "That department exists." : error.message };
  revalidatePath("/users");
  return { ok: "Added." };
}
