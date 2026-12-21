"use server";
import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { env } from "@/lib/env";

export type UserState = { error?: string; ok?: string };
const ROLES = ["owner", "staff", "iso", "referral"] as const;

function links(role: string, partnerId: string | null) {
  return { iso_partner_id: role === "iso" ? partnerId : null, referral_partner_id: role === "referral" ? partnerId : null };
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
  if ((role === "iso" || role === "referral") && !partner_id) return { error: "Partner users must be linked to a partner." };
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
  if ((role === "iso" || role === "referral") && !partner_id) return { error: "Pick a partner" };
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
