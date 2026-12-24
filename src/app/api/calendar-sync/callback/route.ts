import { NextRequest, NextResponse } from "next/server";
import { requireRole } from "@/lib/auth";
import { createAdminClient } from "@/lib/supabase/admin";
import { createClient } from "@/lib/supabase/server";
import { exchangeCode, type Provider } from "@/lib/server/calendar";
import { sessionHash } from "@/lib/server/calendar-session";
import { decryptBlob, encryptBlob, sha256, type VaultBlob } from "@/lib/server/crypto";
import { siteUrl } from "@/lib/server/site";

export const dynamic = "force-dynamic";

/** Step 2: the answer from Google or Microsoft. The state works once, in the session that started it, for ten minutes. */
export async function GET(req: NextRequest) {
  const s = await requireRole("owner", "staff"), q = req.nextUrl.searchParams, site = await siteUrl();
  const back = (note: string) => NextResponse.redirect(`${site}/my-day?calendar=${note}`, { headers: { "Cache-Control": "no-store" } });
  const state = q.get("state") ?? "", code = q.get("code") ?? "";
  const sb = await createClient(), session = await sessionHash(sb);
  if (!state || state.length > 200 || !session) return back("failed");
  const admin = createAdminClient();
  const { data } = await admin.rpc("cal_oauth_take", { p_profile: s.userId, p_session: session, p_state: sha256(state) });
  const started = data as { provider: Provider; verifier: VaultBlob } | null;
  if (!started) return back("failed");
  if (!code || code.length > 4000) return back("cancelled");
  try {
    const t = await exchangeCode(started.provider, code, decryptBlob(started.verifier).toString("utf8"), `${site}/api/calendar-sync/callback`);
    const { error } = await admin.rpc("cal_connect", { p_profile: s.userId, p_provider: started.provider, p_account: t.account, p_email: t.email, p_blob: encryptBlob(Buffer.from(t.refresh)) });
    if (error) throw new Error(error.message);
    return back("connected");
  } catch (e) { console.error("Calendar connection:", e instanceof Error ? e.message : e); return back("failed"); }
}
