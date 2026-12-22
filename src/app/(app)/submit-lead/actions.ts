"use server";
import { requireRole } from "@/lib/auth";
import { type FormState, opt, rpc, str } from "@/lib/form";
export async function submitLead(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("iso", "referral");
  return rpc("submit_partner_lead", { p_dba: str(fd, "dba", 200), p_contact: opt(fd, "contact", 200), p_email: opt(fd, "email", 200), p_phone: opt(fd, "phone", 50), p_notes: opt(fd, "notes", 2000) }, (r) => `Received as ${r as string}. The Merchant Bloom team reviews it first.`, ["/submit-lead"]);
}
