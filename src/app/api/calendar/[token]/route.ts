import { createAdminClient } from "@/lib/supabase/admin";
import { sha256 } from "@/lib/server/crypto";
import { buildIcs } from "@/lib/server/ics";
import { env } from "@/lib/env";

export const dynamic = "force-dynamic";

/** Read-only feed of one person's CRM meetings. The address is the key; anything about a private account is shown only as "Meeting". */
export async function GET(_r: Request, { params }: { params: Promise<{ token: string }> }) {
  const token = (await params).token.replace(/\.ics$/, "");
  const none = () => new Response("Not found", { status: 404 });
  if (token.length < 30 || token.length > 200 || !env.hasServiceRoleKey()) return none();
  const admin = createAdminClient();
  const { data: link } = await admin.from("calendar_links").select("profile_id, profiles!inner(active, role)").eq("feed_hash", sha256(token)).maybeSingle();
  const p = link?.profiles as unknown as { active: boolean; role: string } | undefined;
  if (!link || !p?.active || !["owner", "staff"].includes(p.role)) return none();
  const { data } = await admin.from("meetings").select("id, title, location, starts_at, ends_at, merchant_id, lead_id").eq("owner_id", link.profile_id).neq("status", "cancelled").is("external_id", null)
    .gte("starts_at", new Date(Date.now() - 30 * 86_400_000).toISOString()).order("starts_at").limit(500);
  const items = await Promise.all((data ?? []).map(async (m) => {
    const [a, b] = await Promise.all([m.merchant_id ? admin.rpc("merchant_is_public", { p_merchant_id: m.merchant_id }) : null, m.lead_id ? admin.rpc("lead_is_public", { p_lead_id: m.lead_id }) : null]);
    const open = (!a || a.data === true) && (!b || b.data === true);
    return { uid: m.id as string, title: open ? m.title : "Meeting", location: open ? m.location : null, start: new Date(m.starts_at), end: new Date(m.ends_at) };
  }));
  return new Response(buildIcs(items), { headers: { "Content-Type": "text/calendar; charset=utf-8", "Cache-Control": "private, no-store" } });
}
