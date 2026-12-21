"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, opt, revalidate, rpc, str } from "@/lib/form";
import { toPeriod } from "@/lib/format";

const P = ["/payouts"];

export async function recordDocument(kind: string, payeeId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const doc = str(fd, "doc_type");
  const file = fd.get("file");
  const supabase = await createClient();
  const { error } = await supabase.from("payee_documents").insert({
    payee_kind: kind, payee_id: payeeId, doc_type: doc,
    file_name: file instanceof File && file.size ? file.name.slice(0, 200) : opt(fd, "file_name", 200),
  });
  if (error) return { error: error.message };
  revalidate(...P);
  return { ok: "Recorded. The owner verifies it before any payout." };
}

export async function enterBank(kind: string, payeeId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const last4 = str(fd, "last4");
  if (!/^\d{4}$/.test(last4)) return { error: "Enter only the last 4 digits of the account." };
  const supabase = await createClient();
  const { error } = await supabase.from("payee_bank_accounts").insert({ payee_kind: kind, payee_id: payeeId, bank_name: str(fd, "bank_name", 120), account_last4: last4 });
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
