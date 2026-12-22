"use server";
import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { z } from "zod";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState as Result, opt, rpc, str } from "@/lib/form";

export type FormState = { error?: string; fieldErrors?: Record<string, string> };

const optional = z.string().trim().transform((v) => (v === "" ? null : v));
const schema = z.object({
  mid: z.string().trim().min(4, "MID must be at least 4 characters").max(30),
  dba_name: z.string().trim().min(2, "DBA name is required").max(120),
  legal_name: optional,
  iso_partner_id: optional,
  processor: optional,
  status: z.enum(["pending", "active", "inactive", "closed"]),
  split_pct_override: z.string().trim().transform((v, ctx) => {
    if (v === "") return null;
    const n = Number(v);
    if (Number.isNaN(n) || n < 0 || n > 100) {
      ctx.addIssue({ code: "custom", message: "Split must be between 0 and 100" });
      return z.NEVER;
    }
    return n;
  }),
  contact_name: optional,
  contact_email: optional.refine((v) => v === null || /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(v), "Invalid email"),
  contact_phone: optional,
  city: optional,
  state: optional,
  opened_on: optional,
  location_name: optional,
  assigned_to: optional,
  source: optional,
  documents_due: optional,
  last_contact_at: optional,
  next_action: optional,
  next_action_due: optional,
});

/** Flags with their own rules: house approval is owner-only; restricted is the private owner's. */
function flags(fd: FormData, s: { isOwner: boolean; isPrivateOwner: boolean }) {
  const out: { house_approved?: boolean; restricted?: boolean; originated_by?: string | null } = {};
  if (s.isOwner && fd.has("flags_present")) out.house_approved = fd.get("house_approved") === "on";
  if (s.isOwner && fd.has("originated_by")) out.originated_by = String(fd.get("originated_by")) || null;
  if (s.isPrivateOwner && fd.has("flags_present")) out.restricted = fd.get("restricted") === "on";
  return out;
}

function readNotes(formData: FormData) {
  return String(formData.get("notes") ?? "").trim().slice(0, 4000);
}

/** Internal notes live in a staff-only table (ISO users can never read them). */
async function saveNotes(supabase: Awaited<ReturnType<typeof createClient>>, merchantId: string, notes: string) {
  return supabase.from("merchant_notes").upsert({ merchant_id: merchantId, notes }, { onConflict: "merchant_id" });
}

function parse(formData: FormData) {
  const raw = Object.fromEntries(Object.keys(schema.shape).map((k) => [k, String(formData.get(k) ?? "")]));
  return schema.safeParse(raw);
}

function fieldErrors(error: z.ZodError) {
  const out: Record<string, string> = {};
  for (const issue of error.issues) out[String(issue.path[0])] ??= issue.message;
  return out;
}

export async function createMerchant(_prev: FormState, formData: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const parsed = parse(formData);
  if (!parsed.success) return { error: "Please fix the highlighted fields.", fieldErrors: fieldErrors(parsed.error) };

  const supabase = await createClient();
  // Split overrides are owner-only (the database refuses them from staff too); staff propose them afterwards.
  const row = { ...(s.isOwner ? parsed.data : { ...parsed.data, split_pct_override: null }), ...flags(formData, s) };
  const { data, error } = await supabase.from("merchants").insert(row).select("id").maybeSingle();
  if (error) return { error: error.code === "23505" ? "A merchant with this MID already exists." : error.message };
  if (!data) return { error: "This MID needs the owner's review before it can be added. They have been told." };
  const notes = readNotes(formData);
  if (notes) {
    const { error: nErr } = await saveNotes(supabase, data.id, notes);
    if (nErr) return { error: nErr.message };
  }
  revalidatePath("/merchants");
  redirect(`/merchants/${data.id}`);
}

export async function updateMerchant(id: string, _prev: FormState, formData: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const parsed = parse(formData);
  if (!parsed.success) return { error: "Please fix the highlighted fields.", fieldErrors: fieldErrors(parsed.error) };

  const supabase = await createClient();
  const update: Partial<typeof parsed.data> & ReturnType<typeof flags> = { ...parsed.data, ...flags(formData, s) };
  if (!s.isOwner) {
    // Moving revenue between ISOs is owner-only (the database refuses it too).
    delete update.iso_partner_id;
    delete update.split_pct_override;
  }
  const { data, error } = await supabase.from("merchants").update(update).eq("id", id).select("id");
  if (error) return { error: error.code === "23505" ? "A merchant with this MID already exists." : error.message };
  if (!data?.length) return { error: "Nothing was saved. You don't have permission to edit this merchant, or the MID needs the owner's review." };
  const { error: nErr } = await saveNotes(supabase, id, readNotes(formData));
  if (nErr) return { error: nErr.message };
  revalidatePath(`/merchants/${id}`);
  revalidatePath("/merchants");
  redirect(`/merchants/${id}`);
}

export type ChangeState = { error?: string; ok?: string };

function refreshMerchant(id: string) {
  revalidatePath(`/merchants/${id}`);
  revalidatePath("/merchants");
  revalidatePath("/approvals");
}

/** Staff: ask the owner to move a merchant to another ISO and/or change its split. */
export async function proposeMerchantChange(merchantId: string, _prev: ChangeState, fd: FormData): Promise<ChangeState> {
  await requireRole("owner", "staff");
  const changeIso = fd.get("change_iso") === "on";
  const changeSplit = fd.get("change_split") === "on";
  const iso = String(fd.get("iso_partner_id") ?? "") || null;
  const splitRaw = String(fd.get("split_pct_override") ?? "").trim();
  const split = splitRaw === "" ? null : Number(splitRaw);
  const reason = String(fd.get("reason") ?? "").trim().slice(0, 1000);
  if (!changeIso && !changeSplit) return { error: "Tick what you want to change." };
  if (split !== null && (Number.isNaN(split) || split < 0 || split > 100)) return { error: "Split must be between 0 and 100 (or blank for the partner default)." };
  if (reason.length < 3) return { error: "A reason is required (at least 3 characters)." };
  const supabase = await createClient();
  const { error } = await supabase.rpc("request_merchant_change", {
    p_merchant_id: merchantId, p_change_iso: changeIso, p_iso_partner_id: iso,
    p_change_split: changeSplit, p_split_pct_override: split, p_reason: reason,
  });
  if (error) return { error: error.message };
  refreshMerchant(merchantId);
  return { ok: "Sent to the owner for approval. Nothing changes until it's approved." };
}

export async function decideMerchantChange(requestId: number, merchantId: string, _prev: ChangeState, fd: FormData): Promise<ChangeState> {
  await requireRole("owner");
  const approve = fd.get("decision") === "approve";
  const note = String(fd.get("note") ?? "").trim().slice(0, 1000);
  if (!approve && note.length < 3) return { error: "Give a reason for rejecting; staff will see it." };
  const supabase = await createClient();
  const { error } = await supabase.rpc("decide_merchant_change", { p_request_id: requestId, p_approve: approve, p_note: note || null });
  if (error) return { error: error.message };
  refreshMerchant(merchantId);
  return { ok: approve ? "Approved. The merchant is updated; future imports use the new split." : "Rejected. Nothing was changed." };
}

export async function cancelMerchantChange(requestId: number, merchantId: string): Promise<void> {
  await requireRole("owner", "staff");
  const supabase = await createClient();
  await supabase.rpc("cancel_merchant_change", { p_request_id: requestId });
  refreshMerchant(merchantId);
}

/** An account is closed, never deleted: its history stays. */
export async function setAccountState(id: string, _p: Result, fd: FormData): Promise<Result> {
  await requireRole("owner", "staff");
  const event = str(fd, "event");
  return rpc("set_account_state", { p_merchant: id, p_event: event, p_on: opt(fd, "on"), p_reason: str(fd, "reason", 500) }, `Recorded: ${event}.`, [`/merchants/${id}`, "/merchants", "/applications"]);
}
export async function replaceMid(id: string, _p: Result, fd: FormData): Promise<Result> {
  await requireRole("owner");
  const r = await rpc("replace_mid", { p_merchant: id, p_mid: str(fd, "mid", 40), p_on: opt(fd, "on"), p_reason: str(fd, "reason", 500) }, "Replaced. The new number is linked on this page.", [`/merchants/${id}`, "/merchants"]);
  return r.ok && !r.data ? { error: "Nothing was saved. The designated owner has to add this number." } : r;
}
export async function recordMilestone(id: string, _p: Result, fd: FormData): Promise<Result> {
  await requireRole("owner", "staff");
  return rpc("record_milestone", { p_merchant: id, p_kind: str(fd, "kind"), p_on: opt(fd, "on"), p_source: str(fd, "source", 300) }, "Recorded with its source.", [`/merchants/${id}`, "/merchants", "/applications", "/opportunities"]);
}
