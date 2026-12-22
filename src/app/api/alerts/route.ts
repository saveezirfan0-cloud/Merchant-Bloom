import { NextRequest, NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { preview } from "@/lib/alerts";

export const dynamic = "force-dynamic";

/** The next alerts to show on this screen, at most three; the rest comes with the next call. Handing one over marks it "not confirmed" until the browser reports back. */
export async function POST(req: NextRequest) {
  const sb = await createClient(), { data: { user } } = await sb.auth.getUser();
  if (!user) return NextResponse.json({ error: "Not signed in" }, { status: 401 });
  const body = (await req.json().catch(() => ({}))) as { id?: number; shown?: boolean };
  if (Number.isInteger(body.id)) {
    await sb.from("alert_deliveries").update({ status: body.shown ? "shown" : "failed", updated_at: new Date().toISOString() }).eq("alert_id", body.id).eq("profile_id", user.id).eq("channel", "desktop");
    return NextResponse.json({ ok: true });
  }
  const { data } = await sb.rpc("claim_alerts");
  return NextResponse.json({ alerts: ((data ?? []) as { id: number; kind: string }[]).map((a) => ({ id: a.id, text: preview(a.kind) })) }, { headers: { "Cache-Control": "no-store" } });
}
