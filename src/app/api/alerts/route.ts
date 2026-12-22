import { NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

/** The signed-in person's unread alerts, for the desktop reminder. The database decides which ones those are. */
export async function GET() {
  const sb = await createClient(), { data: { user } } = await sb.auth.getUser();
  if (!user) return NextResponse.json({ error: "Not signed in" }, { status: 401 });
  const { data } = await sb.from("alerts").select("id, title, severity, href").is("read_at", null).is("resolved_at", null).order("id", { ascending: false }).limit(10);
  return NextResponse.json({ alerts: data ?? [] }, { headers: { "Cache-Control": "no-store" } });
}
