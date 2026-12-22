import "server-only";
import { cache } from "react";
import { headers } from "next/headers";
import { notFound, redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { mayOpen } from "@/lib/page-modules";
import type { AppRole, IsoPartner, Profile } from "@/lib/types";

export type Session = {
  userId: string;
  email: string;
  profile: Profile;
  role: AppRole;
  partner: IsoPartner | null;
  isOwner: boolean;
  isStaff: boolean; // owner or staff
  isIso: boolean;
  isReferral: boolean;
  /** Owner flagged as designated AND signed in with two-factor: sees private providers. */
  isPrivateOwner: boolean;
  /** "aal2" once the user has passed a two-factor check in this session. */
  aal: "aal1" | "aal2";
  /** The owner requires two-factor for owner/staff accounts. */
  staffMfaRequired: boolean;
  /** The owner requires two-factor for every account, ISO partners included. */
  allMfaRequired: boolean;
  /** Modules an employee may view. Null for every other role, which has its own rules. */
  modules: string[] | null;
  needsPasswordChange: boolean;
  needsMfa: boolean;
};

/** Signed-in user + profile, once per request, without the account gates. */
export const loadSession = cache(async (): Promise<Session> => {
  const supabase = await createClient();
  const { data: { user } } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  const [{ data: profile }, { data: aalData }, { data: settings }] = await Promise.all([
    supabase.from("profiles").select("*").eq("id", user.id).maybeSingle<Profile>(),
    supabase.auth.mfa.getAuthenticatorAssuranceLevel(),
    supabase.from("app_settings").select("require_staff_mfa, require_mfa_all")
      .maybeSingle<{ require_staff_mfa: boolean; require_mfa_all: boolean }>(),
  ]);
  if (!profile || !profile.role || !profile.active) redirect("/login?error=no_access");

  let partner: IsoPartner | null = null;
  if (profile.iso_partner_id) {
    const { data } = await supabase.from("iso_partners").select("*").eq("id", profile.iso_partner_id).maybeSingle<IsoPartner>();
    partner = data;
  }
  const role = profile.role;
  let modules: string[] | null = null;
  if (role === "staff") {
    const { data } = await supabase.from("module_grants").select("module, expires_at").eq("profile_id", user.id).eq("action", "view").is("revoked_at", null);
    modules = (data ?? []).filter((g) => !g.expires_at || new Date(g.expires_at) > new Date()).map((g) => g.module as string);
  }
  const isStaff = role === "owner" || role === "staff";
  const aal = aalData?.currentLevel === "aal2" ? "aal2" : "aal1";
  const allMfaRequired = Boolean(settings?.require_mfa_all);
  const staffMfaRequired = Boolean(settings?.require_staff_mfa) || allMfaRequired;
  return {
    userId: user.id,
    email: user.email ?? profile.email,
    profile,
    role,
    partner,
    isOwner: role === "owner",
    isStaff,
    isIso: role === "iso",
    isReferral: role === "referral",
    isPrivateOwner: role === "owner" && Boolean(profile.is_designated_owner) && aal === "aal2",
    aal,
    staffMfaRequired,
    allMfaRequired,
    modules,
    needsPasswordChange: Boolean(profile.must_change_password),
    // Also step up when the user has a factor but has not verified it this session.
    needsMfa: aal !== "aal2" && ((isStaff && staffMfaRequired) || allMfaRequired || aalData?.nextLevel === "aal2"),
  };
});

/** Session for the app itself: sends users to /account until required steps are done. */
export async function getSession(): Promise<Session> {
  const s = await loadSession();
  if (s.needsPasswordChange) redirect("/account?required=password");
  if (s.needsMfa) redirect("/account?required=mfa");
  return s;
}

/** Where each role starts. CPA, merchant and referral logins have one screen of their own. */
export const homeFor = (role: AppRole) => ({ cpa: "/cpa", merchant: "/portal", referral: "/referrals" } as Partial<Record<AppRole, string>>)[role] ?? "/dashboard";

/** Owner features on private providers need the designated owner in a two-factor session. */
export async function requirePrivateOwner(): Promise<Session> {
  const session = await requireRole("owner");
  if (!session.isPrivateOwner) { await logDenied("needs the designated owner with two steps"); redirect("/dashboard?error=forbidden"); }
  return session;
}

/** Writes a refused page to the audit log. The path is set by the middleware, without its query. */
export async function logDenied(reason: string) {
  try { await (await createClient()).rpc("log_event", { p_action: "access_denied", p_details: { path: (await headers()).get("x-path") ?? "unknown", reason } }); } catch { /* auditing must never break the page */ }
}
/** A record that is not there, or is not theirs. The answer is the same either way; the attempt is logged. */
export async function refuse(): Promise<never> {
  await logDenied("not found or not permitted");
  notFound();
}

/** Page-level guard. The database enforces the same rules independently (RLS). */
export async function requireRole(...roles: AppRole[]): Promise<Session> {
  const session = await getSession();
  if (!roles.includes(session.role)) await logDenied(`needs ${roles.join(" or ")}`);
  if (!roles.includes(session.role)) redirect(homeFor(session.role) === "/dashboard" ? "/dashboard?error=forbidden" : homeFor(session.role));
  if (!mayOpen((await headers()).get("x-path") ?? "/", session.modules)) { await logDenied("needs a module permission"); redirect("/my-day?error=forbidden"); }
  return session;
}
