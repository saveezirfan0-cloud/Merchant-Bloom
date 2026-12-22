"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { type FormState, opt, revalidate, rpc, str } from "@/lib/form";
import { parseParty } from "@/lib/party";
import { encryptBlob, sha256, sniff, vaultReady } from "@/lib/server/crypto";
import { allowRate } from "@/lib/audit";

const MAX = 4 * 1024 * 1024;

export async function uploadDocument(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const party = parseParty(str(fd, "party")), file = fd.get("file"), kind = str(fd, "kind");
  if (!party) return { error: "Choose who the document belongs to." };
  if (!["id", "w9", "bank_proof", "other"].includes(kind)) return { error: "Choose the kind of document." };
  if (!(file instanceof File) || !file.size) return { error: "Choose a file." };
  if (file.size > MAX) return { error: "Files can be up to 4 MB." };
  if (!vaultReady()) return { error: "Document encryption is not set up on the server yet (VAULT_ENCRYPTION_KEY)." };
  const sb = await createClient();
  if (!(await allowRate(sb, "vault_upload", 30, 600))) return { error: "Too many uploads. Wait a few minutes." };
  // The uploader must be able to see the record; a hidden one answers the same as a missing one.
  const [t, id] = party.lead_id ? ["leads", party.lead_id] : party.merchant_id ? ["merchants", party.merchant_id] : party.payee_kind === "iso" ? ["iso_partners", party.payee_id] : ["referral_partners", party.payee_id];
  const { data: seen } = await sb.from(t as string).select("id").eq("id", id as string).maybeSingle();
  if (!seen) return { error: "Record not found." };
  const bytes = new Uint8Array(await file.arrayBuffer()), mime = sniff(bytes);
  if (!mime) return { error: "Only PDF, PNG and JPEG files are accepted." };
  const { error } = await createAdminClient().rpc("store_vault_document", { p_actor: s.userId, p_doc: { kind, ...party, file_name: file.name.slice(0, 200), mime, size_bytes: bytes.length, sha256: sha256(bytes), expires_on: opt(fd, "expires_on") }, p_blob: encryptBlob(bytes) });
  if (error) return { error: error.message };
  revalidate("/vault", "/payouts", `/leads/${party.lead_id}`, `/merchants/${party.merchant_id}`);
  return { ok: "Encrypted and stored. An authorized reviewer can open it." };
}
export async function reviewDocument(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("review_vault_document", { p_id: id, p_verified: fd.get("decision") === "verify" }, "Recorded.", ["/vault", "/payouts"]);
}
export async function purgeDocument(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("purge_vault_document", { p_id: id, p_reason: str(fd, "reason", 500) }, "The file is removed. Its record stays.", ["/vault"]);
}
export async function setReviewer(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const id = str(fd, "profile_id"), sb = await createClient();
  const { error } = fd.get("decision") === "remove" ? await sb.from("vault_reviewers").delete().eq("profile_id", id) : await sb.from("vault_reviewers").insert({ profile_id: id });
  if (error) return { error: error.code === "23505" ? "Already allowed." : error.message };
  revalidate("/vault");
  return { ok: "Updated." };
}
