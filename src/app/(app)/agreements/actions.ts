"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, num, opt, revalidate, str } from "@/lib/form";

export async function addAgreement(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const [party, id] = str(fd, "party").split(":");
  if (!id) return { error: "Choose who the agreement is with." };
  const col = { processor: "processor_id", iso: "iso_partner_id", referral: "referral_partner_id", merchant: "merchant_id" }[party];
  if (!col) return { error: "Choose who the agreement is with." };
  const { error } = await (await createClient()).from("agreements").insert({ party, [col]: id, title: str(fd, "title", 200), starts_on: opt(fd, "starts_on"), ends_on: opt(fd, "ends_on"), notice_days: num(fd, "notice_days") ?? 60, auto_renews: fd.get("auto_renews") === "on", notes: opt(fd, "notes", 1000) });
  if (error) return { error: error.message };
  revalidate("/agreements");
  return { ok: "Agreement added." };
}
export async function updateAgreement(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const { error } = await (await createClient()).from("agreements").update({ status: str(fd, "status"), ends_on: opt(fd, "ends_on") }).eq("id", id);
  if (error) return { error: error.message };
  revalidate("/agreements");
  return { ok: "Saved." };
}
