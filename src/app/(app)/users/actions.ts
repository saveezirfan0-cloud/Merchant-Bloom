"use server";
import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { env } from "@/lib/env";
import { type FormState, opt, rpc, str } from "@/lib/form";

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
