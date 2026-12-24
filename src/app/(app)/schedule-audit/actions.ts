"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, str } from "@/lib/form";

export async function addAudit(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "units", "billed_rate", "contract_rate", "share_pct");
  if (bad) return { error: bad };
  const units = num(fd, "units"), billed = num(fd, "billed_rate"), contract = num(fd, "contract_rate"), share = num(fd, "share_pct");
  if (units === null || billed === null || contract === null) return { error: "Enter the units and both rates." };
  const { error } = await (await createClient()).from("schedule_audits").insert({ processor_id: str(fd, "processor_id"), item: str(fd, "item", 200), period: `${str(fd, "period")}-01`, units, billed_rate: billed, contract_rate: contract, share_pct: share ?? 100, source_ref: str(fd, "source_ref", 300), note: opt(fd, "note", 1000) });
  if (error) return { error: error.message };
  revalidate("/schedule-audit");
  return { ok: "Added." };
}
export async function setAudit(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const { error } = await (await createClient()).from("schedule_audits").update({ status: str(fd, "status") }).eq("id", id);
  if (error) return { error: error.message };
  revalidate("/schedule-audit");
  return { ok: "Saved." };
}
export async function addRecovery(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "amount");
  if (bad) return { error: bad };
  const amount = num(fd, "amount");
  if (!amount || amount <= 0) return { error: "Enter the amount received." };
  const { error } = await (await createClient()).from("audit_recoveries").insert({ audit_id: id, amount, received_on: str(fd, "received_on"), reference: str(fd, "reference", 200) });
  if (error) return { error: error.code === "23505" ? "That reference is already recorded for this item." : error.message };
  revalidate("/schedule-audit");
  return { ok: "Recorded." };
}
