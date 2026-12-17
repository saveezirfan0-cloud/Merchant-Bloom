import "server-only";
import { cache } from "react";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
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
};

/** Signed-in user + profile, once per request. Redirects if there is no usable session. */
export const getSession = cache(async (): Promise<Session> => {
  const supabase = await createClient();
  const { data: { user } } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  const { data: profile } = await supabase.from("profiles").select("*").eq("id", user.id).maybeSingle<Profile>();
  if (!profile || !profile.role || !profile.active) redirect("/login?error=no_access");

  let partner: IsoPartner | null = null;
  if (profile.iso_partner_id) {
    const { data } = await supabase.from("iso_partners").select("*").eq("id", profile.iso_partner_id).maybeSingle<IsoPartner>();
    partner = data;
  }
  const role = profile.role;
  return {
    userId: user.id,
    email: user.email ?? profile.email,
    profile,
    role,
    partner,
    isOwner: role === "owner",
    isStaff: role === "owner" || role === "staff",
    isIso: role === "iso",
  };
});

/** Page-level guard. The database enforces the same rules independently (RLS). */
export async function requireRole(...roles: AppRole[]): Promise<Session> {
  const session = await getSession();
  if (!roles.includes(session.role)) redirect("/dashboard?error=forbidden");
  return session;
}
