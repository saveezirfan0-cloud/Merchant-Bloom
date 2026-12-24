import "server-only";
import type { SupabaseClient } from "@supabase/supabase-js";
import { buildSealedPdf } from "./sealed-pdf";
import { encryptBlob, sha256 } from "./crypto";

/** Builds the final PDF of a signed agreement and stores it encrypted. Safe to repeat: only the first run stores. */
export async function sealEnvelope(admin: SupabaseClient, id: string): Promise<Uint8Array | null> {
  const [{ data: e }, { data: s }, { data: events }] = await Promise.all([
    admin.from("signing_envelopes").select("*").eq("id", id).maybeSingle(),
    admin.from("signing_secrets").select("signature").eq("envelope_id", id).maybeSingle(),
    admin.from("signing_events").select("event, detail, ip, created_at").eq("envelope_id", id).order("id")]);
  if (!e || e.status !== "signed" || !s?.signature) return null;
  const pdf = await buildSealedPdf({
    ref: e.ref, title: e.title, body: e.body, bodySha256: e.body_sha256, templateVersion: e.template_version, signerName: e.signed_name, signerLegalName: e.signed_legal_name, signerEmail: e.signer_email, typedEmail: e.signed_email ?? "",
    signatureKind: e.signature_kind, signature: s.signature, signedAt: e.signed_at, signedIp: e.signed_ip ?? "", signedAgent: e.signed_agent ?? "", events: events ?? [] });
  const { data, error } = await admin.rpc("finalize_envelope", { p_id: id, p_doc: { file_name: `${e.ref}.pdf`, mime: "application/pdf", size_bytes: pdf.length, sha256: sha256(pdf) }, p_blob: encryptBlob(pdf) });
  if (error) throw new Error(error.message);
  return (data as { result: string }).result === "completed" ? pdf : null;
}

/** Retries agreements that were signed while sealing was unavailable. Each try is counted before it starts; after five the owner is told and it stops. */
export async function sealPending(admin: SupabaseClient) {
  const { data, error: e0 } = await admin.from("signing_envelopes").select("id").eq("status", "signed").lte("seal_tries", 5).order("seal_tries").limit(20);
  let sealed = 0; const errors: string[] = e0 ? [e0.message] : [];
  for (const e of data ?? []) try {
    const { data: go, error } = await admin.rpc("begin_seal", { p_id: e.id });
    if (error) throw new Error(error.message);
    if (go && (await sealEnvelope(admin, e.id))) sealed++;
  } catch (x) { errors.push(x instanceof Error ? x.message : "failed"); }
  return { sealed, errors };
}
