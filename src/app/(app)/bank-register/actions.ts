"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, opt, revalidate, rpc, str } from "@/lib/form";

/** Stores a pointer to the bank details, never the numbers themselves. */
export async function addBankRef(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const row = { merchant_id: str(fd, "merchant_id"), purpose: str(fd, "purpose"), holder: str(fd, "holder", 160), bank_name: str(fd, "bank_name", 120), account_type: str(fd, "account_type"), last4: str(fd, "last4", 4), external_ref: str(fd, "external_ref", 120), source: str(fd, "source", 200), effective_on: opt(fd, "effective_on") };
  if (!/^\d{4}$/.test(row.last4)) return { error: "Enter only the last four digits." };
  if (/\d{8,}/.test(Object.values(row).filter((v) => v !== row.merchant_id).join(" ").replace(/[\s-]/g, ""))) return { error: "This looks like a full account or routing number. Keep it in the processor's portal and store only its reference here." };
  const { error } = await (await createClient()).from("bank_references").insert(row);
  if (error) return { error: error.message };
  revalidate("/bank-register", `/merchants/${row.merchant_id}`);
  return { ok: "Saved. Someone else has to verify it with a known contact." };
}
export async function verifyBankRef(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const yes = str(fd, "decision") === "verify";
  return rpc("verify_bank_reference", { p_id: id, p_ok: yes, p_method: str(fd, "method", 300) }, yes ? "Verified. Any earlier account for this purpose is now marked replaced." : "Rejected.", ["/bank-register"]);
}
