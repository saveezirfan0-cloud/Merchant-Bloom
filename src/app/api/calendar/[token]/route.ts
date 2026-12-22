import { createAdminClient } from "@/lib/supabase/admin";
import { sha256 } from "@/lib/server/crypto";
import { buildIcs, meetingItem, taskItem } from "@/lib/server/ics";
import { env } from "@/lib/env";

export const dynamic = "force-dynamic";

/** Read-only feed of one person's CRM meetings and dated tasks. The address is the key; anything about a private account is shown only as "Meeting" or "Task". */
export async function GET(_r: Request, { params }: { params: Promise<{ token: string }> }) {
  const token = (await params).token.replace(/\.ics$/, "");
  const none = () => new Response("Not found", { status: 404 });
  if (token.length < 30 || token.length > 200 || !env.hasServiceRoleKey()) return none();
  const admin = createAdminClient();
  const { data: link } = await admin.from("calendar_links").select("profile_id, profiles!inner(active, role)").eq("feed_hash", sha256(token)).maybeSingle();
  const p = link?.profiles as unknown as { active: boolean; role: string } | undefined;
  if (!link || !p?.active || !["owner", "staff"].includes(p.role)) return none();
  const since = new Date(Date.now() - 30 * 86_400_000).toISOString();
  const [{ data: meetings }, { data: tasks }, { data: synced }] = await Promise.all([
    admin.from("meetings").select("id, title, location, starts_at, ends_at").eq("owner_id", link.profile_id).neq("status", "cancelled").is("external_id", null).gte("starts_at", since).order("starts_at").limit(500),
    admin.from("tasks").select("id, title, due_on, due_at").eq("assigned_to", link.profile_id).eq("status", "open").gte("due_on", since.slice(0, 10)).order("due_on").limit(500),
    // What the two-way sync already puts in this person's calendar is left out here, so nothing shows twice.
    admin.from("calendar_sync_items").select("record_id, calendar_connections!inner(profile_id, status)").eq("calendar_connections.profile_id", link.profile_id).neq("calendar_connections.status", "disconnected").not("event_id", "is", null).order("id", { ascending: false }).limit(1000),
  ]);
  const twice = new Set((synced ?? []).map((x) => x.record_id as string));
  const open = async (href: string) => (await admin.rpc("record_is_public", { p_href: href })).data === true;
  const items = await Promise.all([
    ...(meetings ?? []).filter((m) => !twice.has(m.id)).map(async (m) => meetingItem(m, await open(`/meetings?id=${m.id}`))), ...(tasks ?? []).filter((t) => !twice.has(t.id)).map(async (t) => taskItem(t, await open(`/tasks/${t.id}`)))]);
  return new Response(buildIcs(items), { headers: { "Content-Type": "text/calendar; charset=utf-8", "Cache-Control": "private, no-store" } });
}
