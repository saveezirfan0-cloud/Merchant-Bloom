import { NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { allowRate } from "@/lib/audit";
import { decryptBlob, sha256 } from "@/lib/server/crypto";

/** Opens one vault file. The database decides and logs every attempt, refused ones included. */
export async function GET(_req: Request, { params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const none = () => NextResponse.json({ error: "Not found" }, { status: 404 });
  if (!/^[0-9a-f-]{36}$/i.test(id)) return none();
  const sb = await createClient();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return NextResponse.json({ error: "Not signed in" }, { status: 401 });
  if (!(await allowRate(sb, "vault_open", 60, 600))) return NextResponse.json({ error: "Too many downloads. Wait a few minutes." }, { status: 429 });
  const { data: allowed } = await sb.rpc("open_vault_document", { p_document_id: id });
  if (allowed !== true) return none();
  const admin = createAdminClient();
  const [{ data: doc }, { data: blob }] = await Promise.all([admin.from("vault_documents").select("ref, mime, sha256").eq("id", id).single(), admin.from("vault_blobs").select("key_id, iv, tag, ciphertext").eq("document_id", id).single()]);
  if (!doc || !blob) return none();
  try {
    const data = decryptBlob(blob);
    if (sha256(data) !== doc.sha256) return NextResponse.json({ error: "This file does not match its fingerprint." }, { status: 500 });
    const ext = { "application/pdf": "pdf", "image/png": "png", "image/jpeg": "jpg" }[doc.mime as string] ?? "bin";
    return new NextResponse(new Uint8Array(data), { headers: { "Content-Type": doc.mime, "Content-Disposition": `attachment; filename="${doc.ref}.${ext}"`, "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff" } });
  } catch { return NextResponse.json({ error: "This file could not be decrypted." }, { status: 500 }); }
}
