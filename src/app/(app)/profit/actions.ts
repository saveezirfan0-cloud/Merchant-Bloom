"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, rpc, str } from "@/lib/form";

export async function addExpense(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "amount");
  if (bad) return { error: bad };
  const amount = num(fd, "amount"), kind = str(fd, "kind");
  if (!amount) return { error: "Enter an amount." };
  if (kind === "service" && !fd.get("merchant_id")) return { error: "Choose the account this service cost belongs to." };
  const { error } = await (await createClient()).from("business_expenses").insert({ kind, incurred_on: str(fd, "incurred_on"), amount, description: str(fd, "description", 300), merchant_id: opt(fd, "merchant_id") });
  if (error) return { error: error.message };
  revalidate("/profit", "/locations");
  return { ok: "Recorded." };
}
export async function voidExpense(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("void_expense", { p_id: id, p_reason: str(fd, "reason", 300) }, "Voided. The entry stays on record.", ["/profit", "/locations"]);
}
