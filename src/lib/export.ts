import "server-only";
import { NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { allowRate } from "@/lib/audit";

/** Returns the caller's session (or a 401 response). Exports always run under the caller's RLS. */
export async function exportContext(roles: string[] = ["owner", "iso"]) {
  const supabase = await createClient();
  const { data: { user } } = await supabase.auth.getUser();
  if (!user) return { error: NextResponse.json({ error: "Not signed in" }, { status: 401 }) } as const;
  const { data: profile } = await supabase.from("profiles")
    .select("role, active, iso_partner_id, must_change_password").eq("id", user.id).maybeSingle();
  if (!profile?.role || !profile.active) return { error: NextResponse.json({ error: "No access" }, { status: 403 }) } as const;
  if (profile.must_change_password) return { error: NextResponse.json({ error: "Change your temporary password first" }, { status: 403 }) } as const;
  // Full exports are owner-only. ISO partners may download their own rows (RLS limits them).
  if (profile.role === "staff") {
    return { error: NextResponse.json({ error: "Exports are limited to the owner. Ask the owner for a copy." }, { status: 403 }) } as const;
  }
  if (!roles.includes(profile.role)) return { error: NextResponse.json({ error: "No access" }, { status: 403 }) } as const;
  // Two-factor (when required) is enforced in the database: staff below aal2 read nothing.
  if (!(await allowRate(supabase, "export", 30, 600))) {
    return { error: NextResponse.json({ error: "Too many exports. Try again in a few minutes." }, { status: 429 }) } as const;
  }
  return { supabase, profile } as const;
}

export function csvResponse(csv: string, filename: string) {
  return new NextResponse(csv, {
    headers: {
      "Content-Type": "text/csv; charset=utf-8",
      "Content-Disposition": `attachment; filename="${filename.replace(/[^\w.-]/g, "_")}"`,
      "Cache-Control": "no-store",
    },
  });
}
