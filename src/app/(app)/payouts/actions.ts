"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, fullNumber, opt, revalidate, rpc, str } from "@/lib/form";
import { toPeriod } from "@/lib/format";

const P = ["/payouts"];

export async function recordDocument(kind: string, payeeId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const doc = str(fd, "doc_type");
  const file = fd.get("file"), file_name = file instanceof File && file.size ? file.name.slice(0, 200) : opt(fd, "file_name", 200);
  if (!file_name) return { error: "Enter the file name or a reference, so the owner knows what to check." };
  const supabase = await createClient();
  const { error } = await supabase.from("payee_documents").insert({
    payee_kind: kind, payee_id: payeeId, doc_type: doc, file_name,
  });
  if (error) return { error: error.message };
  revalidate(...P);
  return { ok: "Recorded. The owner verifies it before any payout." };
}

export async function enterBank(kind: string, payeeId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const last4 = str(fd, "last4");
  if (!/^\d{4}$/.test(last4)) return { error: "Enter only the last 4 digits of the account." };
  const row = { bank_name: str(fd, "bank_name", 120), holder: opt(fd, "holder", 160), external_ref: opt(fd, "external_ref", 120) };
  if (fullNumber(row.bank_name, row.holder, row.external_ref)) return { error: "This looks like a full account number. Store only the last four digits and a reference." };
  const supabase = await createClient();
  const { error } = await supabase.from("payee_bank_accounts").insert({ payee_kind: kind, payee_id: payeeId, account_last4: last4, ...row, account_type: opt(fd, "account_type"), effective_on: opt(fd, "effective_on") });
  if (error) return { error: error.message };
  revalidate(...P);
  return { ok: "Bank change recorded. Payouts stay on hold until someone else verifies it independently." };
}

export async function verifyDocument(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("verify_payee_document", { p_id: id, p_verified: str(fd, "decision") !== "reject", p_note: opt(fd, "note", 500) }, "Saved.", P);
}

export async function verifyBank(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("verify_bank_account", { p_id: id, p_verified: str(fd, "decision") !== "reject", p_method: str(fd, "method", 500) }, "Saved.", P);
}

export async function buildBatch(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const period = toPeriod(str(fd, "period"));
  if (!period) return { error: "Choose the month." };
  const sb = await createClient();
  const [{ data: due }, { data: taken }] = await Promise.all([sb.from("payee_periods").select("payee_kind, payee_id").eq("period", period).gt("payable", 0), sb.from("payout_items").select("payee_kind, payee_id").eq("period", period).neq("status", "removed")]);
  const paid = new Set((taken ?? []).map((i) => i.payee_kind + i.payee_id));
  if (due && due.every((d) => paid.has(d.payee_kind + d.payee_id))) return { error: due.length ? "Everyone due for this month is already in a run." : "Nothing to pay for this month yet. Close the partner statements first." };
  return rpc("build_payout_batch", { p_period: period, p_cadence: ["weekly", "biweekly"].includes(str(fd, "cadence")) ? str(fd, "cadence") : "monthly" }, (d) => {
    const r = d as { items: number; already_in_another_run: number };
    return `Run created with ${r.items} payout(s)${r.already_in_another_run ? `; ${r.already_in_another_run} skipped because they are already in another run` : ""}.`;
  }, P);
}

export async function approveBatch(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("approve_payout_batch", { p_batch_id: id }, "Approved. Any change to this run will void the approval.", P);
}

export async function releaseItem(id: number, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("release_payout_item", { p_item_id: id }, (d) => {
    const r = d as { reference: string; repeat: boolean };
    return r.repeat ? `Already released as ${r.reference} — nothing sent twice.` : `Simulated release ${r.reference}. No money moved.`;
  }, P);
}

export async function recordOutcome(reference: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("record_transfer_outcome", { p_reference: reference, p_outcome: str(fd, "outcome"), p_note: opt(fd, "note", 500) }, "Outcome recorded.", P);
}

/** Which documents a payee needs. Agreement and bank proof always stay required; the database enforces it. */
export async function setRequirement(kind: string, payeeId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const sb = await createClient(), key = { payee_kind: kind, payee_id: payeeId, doc_type: str(fd, "doc_type") }, row = { setting: str(fd, "setting"), hidden: fd.get("hidden") === "on", reason: str(fd, "reason", 500) };
  const old = await sb.from("payee_requirements").update(row).match(key).select("id");
  const { error } = old.error || old.data.length ? old : await sb.from("payee_requirements").insert({ ...key, ...row });
  if (error) return { error: error.message };
  revalidate(...P);
  return { ok: "Saved." };
}
export async function grantException(kind: string, payeeId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const { error } = await (await createClient()).from("payee_exceptions").insert({ payee_kind: kind, payee_id: payeeId, doc_type: str(fd, "doc_type"), reason: str(fd, "reason", 500), evidence: str(fd, "evidence", 500), expires_on: opt(fd, "expires_on") });
  if (error) return { error: error.message };
  revalidate(...P);
  return { ok: "Exception recorded. The hold returns when it ends." };
}
export async function revokeException(id: number, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  const { error } = await (await createClient()).from("payee_exceptions").update({ revoked_at: new Date().toISOString() }).eq("id", id).is("revoked_at", null);
  if (error) return { error: error.message };
  revalidate(...P);
  return { ok: "Ended." };
}
export async function decideTermination(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("decide_termination", { p_id: id, p_decision: str(fd, "decision"), p_reason: str(fd, "reason", 500), p_evidence: str(fd, "evidence", 500), p_effective: opt(fd, "effective_on") }, "Decision recorded.", P);
}
