import "server-only";
import type { createClient } from "@/lib/supabase/server";
import { sha256 } from "./crypto";

/** Names this one sign-in, so a calendar connection can only be finished in the session that started it. */
export async function sessionHash(sb: Awaited<ReturnType<typeof createClient>>): Promise<string | null> {
  const { data: { user } } = await sb.auth.getUser();   // checks the token before anything in it is read
  const { data: { session } } = await sb.auth.getSession();
  if (!user || !session) return null;
  const claims = JSON.parse(Buffer.from(session.access_token.split(".")[1] ?? "", "base64url").toString("utf8")) as { sub?: string; session_id?: string };
  return claims.sub === user.id && claims.session_id ? sha256(claims.session_id) : null;
}
