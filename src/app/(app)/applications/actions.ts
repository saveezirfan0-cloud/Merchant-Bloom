"use server";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, rows, rpc, str } from "@/lib/form";

const here = (id: string) => [`/applications/${id}`, "/applications", "/opportunities"];
export async function startApplication(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const p = Object.fromEntries(["source_key", "lead_id", "legal_entity_id", "site_id", "program_id", "product", "dba_name", "iso_partner_id", "assigned_to", "duplicate_reason"].map((k) => [k, str(fd, k, 300)]));
  const r = await rpc("create_application", { p }, "Started.", ["/applications"]);
  if (r.error) return r;
  redirect(`/applications/${(r.data as { id: string }).id}`);
}
export async function saveAnswers(id: string, version: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const data: Record<string, { v: string; s: string }> = {};
  for (const k of fd.keys()) if (k.startsWith("v:")) data[k.slice(2)] = { v: str(fd, k, 4000), s: str(fd, `s:${k.slice(2)}`) || "known" };
  return rpc("save_application", { p_id: id, p_version: version, p_data: data, p_reason: opt(fd, "reason", 300) }, (v) => (v === version ? "Nothing changed." : `Saved as version ${v}. Any earlier approval no longer counts.`), here(id));
}
export async function moveApplication(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("move_application", { p_id: id, p_to: str(fd, "to"), p_on: opt(fd, "on"), p_reason: opt(fd, "reason", 500), p_receipt: opt(fd, "receipt", 200), p_raw: opt(fd, "raw", 200) }, (d) => (d ? "Recorded." : "It is already in that stage."), here(id));
}
export async function approveApplication(id: string, version: number, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("approve_application", { p_id: id, p_version: version }, `Version ${version} is approved for submission.`, here(id));
}
export async function reviewEligibility(id: string, version: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("review_eligibility", { p_id: id, p_version: version, p_outcome: str(fd, "outcome"), p_note: str(fd, "note", 1000) }, "Review recorded.", here(id));
}
export async function attachProof(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("attach_proof", { p_id: id, p_kind: str(fd, "kind"), p_document: str(fd, "document"), p_expires: opt(fd, "expires") }, "Linked. The file stays in the vault.", here(id));
}
export async function assignApplication(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const { data, error } = await (await createClient()).from("applications").update({ assigned_to: opt(fd, "assigned_to"), backup_to: opt(fd, "backup_to"), next_action: opt(fd, "next_action", 300), next_action_due: opt(fd, "next_action_due"), iso_partner_id: opt(fd, "iso_partner_id"), site_id: opt(fd, "site_id") }).eq("id", id).select("id");
  if (error || !data?.length) return { error: error?.message ?? "You cannot change this application." };
  revalidate(...here(id));
  return { ok: "Saved." };
}
export async function useCurrentForm(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("use_current_form", { p_id: id }, "Moved to the current form. Answers that fit were kept.", here(id));
}
export async function resubmit(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  const r = await rpc("resubmit_application", { p_id: id }, "Started.", here(id));
  if (r.error) return r;
  redirect(`/applications/${(r.data as { id: string }).id}`);
}
export async function registerAccount(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const p = Object.fromEntries(["application_id", "mid", "issuance_ref", "opened_on", "dba_name", "program_id", "legal_entity_id", "site_id", "product", "iso_partner_id", "assigned_to"].map((k) => [k, str(fd, k, 200)]));
  const r = await rpc("register_account", { p }, "Registered.", ["/merchants", "/applications", "/opportunities"]);
  if (r.error) return r;
  if (!r.data) return { error: "This MID needs the owner's review before it can be added. They have been told." };
  redirect(`/merchants/${r.data}`);
}
export async function addEstimate(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "monthly_amount");
  if (bad) return { error: bad };
  const { error } = await (await createClient()).from("revenue_estimates").insert({ application_id: id, monthly_amount: num(fd, "monthly_amount"), basis: str(fd, "basis", 500), rate_status: str(fd, "rate_status"), source_date: opt(fd, "source_date") });
  if (error) return { error: error.message };
  revalidate(...here(id));
  return { ok: "Saved as a projection. It never enters the books." };
}
// ---- setup -------------------------------------------------------------------------------------
const slug = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, "_").replace(/^[^a-z]+|_+$/g, "").slice(0, 40);
export async function saveForm(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const fields = rows(fd, "fields").filter((r) => String(r.label ?? "").trim()).map((r) => {
    const s = (k: string) => String(r[k] ?? "").trim(), [when, op, value] = s("when").split(/\s*(=|>)\s*/);
    return { key: s("key") || slug(s("label")), label: s("label"), section: s("section") || "Other", type: s("type"), ...(r.required ? { required: true } : {}), ...(r.may_be_na ? { may_be_na: true } : {}), ...(s("mix") ? { mix: slug(s("mix")) } : {}),
      ...(s("type") === "select" ? { options: s("options").split(",").map((x) => x.trim()).filter(Boolean) } : {}), ...(when && op && value ? { needs_when: op === ">" ? { field: when, above: Number(value) || 0 } : { field: when, is: value } } : {}) };
  });
  return rpc("save_application_template", { p_program: opt(fd, "program"), p_name: str(fd, "name", 160), p_fields: fields, p_proofs: fd.getAll("proof").map(String), p_physical: fd.get("physical") === "on", p_note: opt(fd, "note", 1000) }, "Saved as a new version. Applications already started keep their form until someone moves them.", ["/applications/setup"]);
}
export async function addRule(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const { error } = await (await createClient()).from("program_rules").insert({ program_id: str(fd, "program_id"), kind: str(fd, "kind"), mode: str(fd, "mode"), value: str(fd, "value", 500), source_ref: str(fd, "source_ref", 300), evidence_on: opt(fd, "evidence_on"), expires_on: opt(fd, "expires_on") });
  if (error) return { error: error.message };
  revalidate("/applications/setup");
  return { ok: "Rule added. Earlier reviews keep the rules they were made with." };
}
export async function retireRule(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  const { data, error } = await (await createClient()).from("program_rules").update({ superseded_at: new Date().toISOString() }).eq("id", id).select("id");
  if (error || !data?.length) return { error: error?.message ?? "Rule not found." };
  revalidate("/applications/setup");
  return { ok: "Retired. It stays in the history." };
}
