import { NextRequest } from "next/server";
import { env } from "@/lib/env";
import { receive, validSignature, type ConnectMessage } from "@/lib/server/docusign";
import { createAdminClient } from "@/lib/supabase/admin";

export const dynamic = "force-dynamic";
export const maxDuration = 30;

/** DocuSign Connect calls this. The signature covers the raw body, so it is checked before anything is read from it. */
export async function POST(req: NextRequest) {
  if (!process.env.DOCUSIGN_CONNECT_KEYS || !env.hasServiceRoleKey()) return new Response("Not configured", { status: 503 });
  if (Number(req.headers.get("content-length") ?? 0) > 2_000_000) return new Response("Too large", { status: 413 });
  const raw = await req.text();
  if (raw.length > 2_000_000) return new Response("Too large", { status: 413 });
  if (!validSignature(raw, [1, 2, 3, 4, 5].map((n) => req.headers.get(`x-docusign-signature-${n}`)))) return new Response("Not allowed", { status: 401 });
  let message: ConnectMessage;
  try { message = JSON.parse(raw) as ConnectMessage; } catch { return new Response("Bad request", { status: 400 }); }
  // A known-bad message is acknowledged so DocuSign stops repeating it. A database fault is not, so it comes again.
  try { return Response.json({ result: await receive(createAdminClient(), message) }); } catch { return new Response("Try again", { status: 500 }); }
}
