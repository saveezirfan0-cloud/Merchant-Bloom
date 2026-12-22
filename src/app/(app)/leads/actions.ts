"use server";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, opt, revalidate, rpc, str } from "@/lib/form";

export async function createLead(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const dba = str(fd, "dba_name", 200);
  if (dba.length < 2) return { error: "Enter the business (DBA) name." };
  const supabase = await createClient();
  const { data, error } = await supabase.from("leads").insert({
    dba_name: dba, legal_name: opt(fd, "legal_name", 200), owner_name: opt(fd, "owner_name", 200),
    contact_name: opt(fd, "contact_name", 200), contact_email: opt(fd, "contact_email", 200), contact_phone: opt(fd, "contact_phone", 50),
    source: opt(fd, "source", 120), processor_id: opt(fd, "processor_id"), iso_partner_id: opt(fd, "iso_partner_id"),
    assigned_to: opt(fd, "assigned_to"), next_action: opt(fd, "next_action", 300), next_action_due: opt(fd, "next_action_due"),
  }).select("id").single();
  if (error) return { error: error.message };
  revalidate("/leads");
  redirect(`/leads/${data.id}`);
}

export async function updateLead(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const supabase = await createClient();
  const { data, error } = await supabase.from("leads").update({
    next_action: opt(fd, "next_action", 300), next_action_due: opt(fd, "next_action_due"),
    documents_due: opt(fd, "documents_due", 300), last_contact_at: opt(fd, "last_contact_at"),
    assigned_to: opt(fd, "assigned_to"), notes: opt(fd, "notes", 4000),
  }).eq("id", id).select("id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Lead not found." };
  revalidate(`/leads/${id}`, "/leads");
  return { ok: "Saved." };
}

export async function moveStage(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("move_lead_stage", { p_lead_id: id, p_stage: str(fd, "stage"), p_reason: opt(fd, "reason", 500) },
    "Stage updated and recorded.", [`/leads/${id}`, "/leads"]);
}

export async function addClaim(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const partner = str(fd, "referral_partner_id");
  if (!partner) return { error: "Choose the referral partner making the claim." };
  return rpc("add_referral_claim", { p_lead_id: id, p_referral_partner_id: partner, p_note: opt(fd, "note", 500) },
    "Claim recorded. The owner decides before any credit.", [`/leads/${id}`]);
}

export async function decideClaim(leadId: string, claimId: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("decide_referral_claim", { p_claim_id: claimId, p_accept: str(fd, "decision") === "accept", p_note: str(fd, "note", 500) },
    "Decision recorded.", [`/leads/${leadId}`]);
}

export async function convertLead(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const res = await rpc("convert_lead", { p_lead_id: id, p_processor: str(fd, "processor"), p_mid: str(fd, "mid", 40), p_location: opt(fd, "location", 120) },
    "Account created.", [`/leads/${id}`, "/merchants"]);
  if (res.error) return res;
  if (!res.data) return { error: "This MID needs the owner's review before it can be added. They have been told." };
  redirect(`/merchants/${res.data as string}`);
}

/** Takes a lead a partner submitted into the pipeline. Split, pricing and credit are still decided separately. */
export async function acceptPartnerLead(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("accept_partner_lead", { p_lead_id: id }, "Accepted.", ["/leads", `/leads/${id}`]);
}
