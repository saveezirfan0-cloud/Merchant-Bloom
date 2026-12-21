"use server";
import { headers } from "next/headers";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { type FormState, num, revalidate, rpc, str } from "@/lib/form";
import { parseParty } from "@/lib/party";
import { newToken, sha256, vaultReady } from "@/lib/server/crypto";
import { dispatchOutbox } from "@/lib/server/mailer";
import { sealEnvelope } from "@/lib/server/seal";

const at = (id: string) => ["/signing", `/signing/${id}`, "/my-day"];
const fieldsOf = (fd: FormData) => Object.fromEntries([...fd.entries()].filter(([k, v]) => k.startsWith("f_") && typeof v === "string").map(([k, v]) => [k.slice(2), String(v).trim().slice(0, 2000)]));

export async function saveTemplate(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("save_template", { p_name: str(fd, "name", 120), p_body: str(fd, "body", 60_000) }, "Saved as a new version. Agreements already sent keep the version they were sent with.", ["/signing"]);
}
export async function createEnvelope(templateId: string, party: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const p = parseParty(party);
  if (!p) return { error: "Choose who signs." };
  const r = await rpc("save_envelope", { p_id: null, p_template_id: templateId, p_lead_id: p.lead_id, p_merchant_id: p.merchant_id, p_payee_kind: p.payee_kind, p_payee_id: p.payee_id, p_fields: fieldsOf(fd) }, "ok", ["/signing"]);
  if (r.error) return r;
  redirect(`/signing/${r.data as string}`);
}
export async function editEnvelope(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("save_envelope", { p_id: id, p_template_id: null, p_lead_id: null, p_merchant_id: null, p_payee_kind: null, p_payee_id: null, p_fields: fieldsOf(fd) }, "Saved. It needs approval again.", at(id));
}
export async function submitEnvelope(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("submit_envelope", { p_id: id }, "Sent to the owner for approval.", at(id));
}
/** Approves exactly the text that was on screen. The link's token is stored only as a hash. */
export async function approveEnvelope(id: string, bodySha: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  if (!vaultReady()) return { error: "Document encryption is not set up on the server yet (VAULT_ENCRYPTION_KEY)." };
  const token = newToken(); const h = await headers();
  const origin = process.env.NEXT_PUBLIC_SITE_URL ?? `${h.get("x-forwarded-proto") ?? "http"}://${h.get("host")}`;
  const r = await rpc("approve_envelope", { p_id: id, p_body_sha256: bodySha, p_token_hash: sha256(token), p_link: `${origin}/sign/${token}`, p_days: num(fd, "days") ?? 14 }, "Approved and sent to the signer.", at(id));
  if (!r.error) await dispatchOutbox(createAdminClient()).catch(() => undefined); // the scheduled job retries
  return r;
}
export async function voidEnvelope(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("void_envelope", { p_id: id, p_reason: str(fd, "reason", 500) }, "Voided. The link no longer works.", at(id));
}
export async function resolveReview(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const ok = fd.get("decision") === "approve";
  const r = await rpc("resolve_signing_review", { p_id: id, p_accept: ok, p_note: str(fd, "note", 500) }, ok ? "Accepted." : "Rejected and voided.", at(id));
  return r.error || !ok ? r : sealNow(id, {});
}
export async function sealNow(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  const { data } = await (await createClient()).from("signing_envelopes").select("id").eq("id", id).maybeSingle();
  if (!data) return { error: "Agreement not found." };
  try { await sealEnvelope(createAdminClient(), id); } catch (e) { return { error: e instanceof Error ? e.message : "Could not seal the agreement." }; }
  revalidate(...at(id));
  return { ok: "Sealed and stored in the vault." };
}
