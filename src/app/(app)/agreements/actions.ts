"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, str } from "@/lib/form";

const badTerms = (fd: FormData) => badNumber(fd, "etf_amount") ?? (["amount", "percent"].includes(str(fd, "etf_kind")) && num(fd, "etf_amount") === null ? "Enter the early termination fee." : null);
const terms = (fd: FormData) => {
  const kind = opt(fd, "etf_kind");
  return { etf_kind: kind, etf_amount: kind === "amount" || kind === "percent" ? num(fd, "etf_amount") : null, etf_formula: kind === "formula" ? opt(fd, "etf_formula", 1000) : null, etf_expires_on: !kind || kind === "none" ? null : opt(fd, "etf_expires_on"), reserve_terms: opt(fd, "reserve_terms", 1000), settlement_terms: opt(fd, "settlement_terms", 1000) };
};
export async function addAgreement(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "notice_days") ?? badTerms(fd);
  if (bad) return { error: bad };
  const [party, id] = str(fd, "party").split(":");
  if (!id) return { error: "Choose who the agreement is with." };
  if (!str(fd, "ends_on")) return { error: "Enter the date it ends." };
  const col = { processor: "processor_id", iso: "iso_partner_id", referral: "referral_partner_id", merchant: "merchant_id" }[party];
  if (!col) return { error: "Choose who the agreement is with." };
  const { error } = await (await createClient()).from("agreements").insert({ party, [col]: id, title: str(fd, "title", 200), starts_on: opt(fd, "starts_on"), ends_on: opt(fd, "ends_on"), notice_days: num(fd, "notice_days") ?? 60, auto_renews: fd.get("auto_renews") === "on", notes: opt(fd, "notes", 1000), ...terms(fd) });
  if (error) return { error: error.message };
  revalidate("/agreements");
  return { ok: "Agreement added." };
}
export async function updateAgreement(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  if (!str(fd, "ends_on")) return { error: "Enter the date it ends." };
  const { error } = await (await createClient()).from("agreements").update({ status: str(fd, "status"), ends_on: opt(fd, "ends_on") }).eq("id", id);
  if (error) return { error: error.message };
  revalidate("/agreements");
  return { ok: "Saved." };
}

export async function saveTerms(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badTerms(fd);
  if (bad) return { error: bad };
  const { error } = await (await createClient()).from("agreements").update(terms(fd)).eq("id", id);
  if (error) return { error: error.message };
  revalidate("/agreements");
  return { ok: "Saved." };
}
