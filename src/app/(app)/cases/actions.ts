"use server";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { env } from "@/lib/env";
import { type FormState, badNumber, num, opt, revalidate, rows, rpc, str } from "@/lib/form";
import { can } from "@/lib/links";
import { localToIso, thisMonth } from "@/lib/time";
import { allowRate } from "@/lib/audit";
import { aiConfig, draftReply, templateDraft, worstCase, type Fact } from "@/lib/server/ai";
import { lookupReady, processorLookup } from "@/lib/server/lookup";

const both = (id: string) => ["/cases", `/cases/${id}`, "/my-day"];

export async function createCase(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const p = { ...Object.fromEntries(["type_code", "subject", "description", "merchant_id", "application_id", "assigned_to", "backup_to", "priority", "template_id", "choice_reason", "open_key"].map((k) => [k, str(fd, k, 5000)])), due_at: localToIso(str(fd, "due_at")) ?? "" };
  const r = await rpc("open_case", { p }, "Opened.", ["/cases", "/my-day"]);
  if (r.error) return r;
  redirect(`/cases/${r.data}`);
}
/** One step of a case: tick a check, attach a document, assign, finish, or (owner) allow an exception or reopen. */
export async function caseStep(taskId: number, caseId: string, action: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("case_step", { p_task: taskId, p_action: action, p_value: opt(fd, "value", 1000) }, { done: "Step finished.", attach: "Document attached.", assign: "Assigned.", exception: "Exception recorded.", reopen: "Reopened." }[action] ?? "Saved.", both(caseId));
}
export async function saveTemplate(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const tasks = rows(fd, "tasks").filter((r) => String(r.title ?? "").trim()).map((r) => ({ title: String(r.title).trim(), department: String(r.department ?? ""), instructions: String(r.instructions ?? ""), days: String(r.days ?? "").trim(), required: Boolean(r.required), attachment: Boolean(r.attachment),
    checks: String(r.checks ?? "").split(";").map((c) => c.trim()).filter(Boolean).map((c) => { const optional = c.endsWith("?"), [a, b] = c.replace(/\?$/, "").split(":"); return { section: b ? a.trim() : "", label: (b ?? a).trim(), required: !optional }; }) }));
  return rpc("save_case_template", { p: { type_code: str(fd, "type_code"), program_id: str(fd, "program_id"), name: str(fd, "name", 160), description: str(fd, "description", 1000), is_default: fd.get("is_default") === "on", tasks } }, "Saved as a new version. Open cases keep the steps they started with.", ["/cases/templates"]);
}
export async function addCaseType(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const label = str(fd, "label", 80);
  const { error } = await (await createClient()).from("case_types").insert({ code: label.toLowerCase().replace(/[^a-z0-9]+/g, "_").replace(/^_|_$/g, ""), label, category: str(fd, "category", 60) || "Other", department: opt(fd, "department", 60), description: opt(fd, "description", 300), case_kind: str(fd, "case_kind") || "support" });
  if (error) return { error: error.code === "23505" ? "That case type exists." : error.message };
  revalidate("/cases/templates");
  return { ok: "Added." };
}

export async function updateCase(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const bad = badNumber(fd, "dispute_amount", "settled_amount");
  if (bad) return { error: bad };
  const due = localToIso(str(fd, "due_at"));
  const patch: Record<string, unknown> = { status: str(fd, "status"), priority: str(fd, "priority"), assigned_to: opt(fd, "assigned_to"), backup_to: opt(fd, "backup_to"), resolution: opt(fd, "resolution", 3000) };
  if (due) patch.due_at = due;
  if (fd.has("dispute_outcome")) Object.assign(patch, { dispute_ref: opt(fd, "dispute_ref", 100), dispute_reason: opt(fd, "dispute_reason", 300), dispute_amount: num(fd, "dispute_amount"), settled_amount: num(fd, "settled_amount"), dispute_outcome: opt(fd, "dispute_outcome") });
  if (fd.has("terminal_id")) patch.terminal_id = opt(fd, "terminal_id");
  const { data, error } = await (await createClient()).from("cases").update(patch).eq("id", id).select("id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Case not found." };
  revalidate(...both(id));
  return { ok: "Case updated." };
}

export async function addNote(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("add_case_note", { p_case_id: id, p_body: str(fd, "body", 4000) }, "Note added.", both(id));
}

export async function confirmIdentity(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("confirm_case_identity", { p_case_id: id, p_merchant_id: opt(fd, "merchant_id"), p_note: str(fd, "note", 1000) }, "Identity confirmed.", both(id));
}

/** Writes a draft from dated facts. It is never sent: a person approves the text, copies it and sends it. */
export async function makeDraft(id: string, _p: FormState): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  if (!(await can("cases", "edit"))[0]) return { error: "You do not have permission to change cases." };
  if (!env.hasServiceRoleKey()) return { error: "SUPABASE_SERVICE_ROLE_KEY is not configured on the server." };
  const sb = await createClient();
  const { data: c } = await sb.from("cases").select("id, subject, description, private, merchant_id").eq("id", id).maybeSingle();
  if (!c) return { error: "Case not found." };
  const { data: f, error } = await sb.rpc("case_facts", { p_case_id: id });
  if (error) return { error: error.message };
  if (f?.blocked) return { error: f.blocked };
  if (!(await allowRate(sb, "ai_draft", 30, 3600))) return { error: "Too many drafts in the last hour." };
  const [{ data: msg }, { data: set }, { data: m }] = await Promise.all([
    sb.from("mailbox_messages").select("body").eq("case_id", id).order("received_at", { ascending: false }).limit(1).maybeSingle(),
    sb.from("ops_settings").select("ai_enabled, ai_monthly_cap_usd").maybeSingle(),
    sb.from("merchants").select("contact_name").eq("id", c.merchant_id).maybeSingle(),
  ]);
  const x = { subject: c.subject as string, message: (msg?.body ?? c.description ?? "") as string, firstName: (m?.contact_name ?? "").split(" ")[0], facts: (f?.facts ?? []) as Fact[] };

  // Private accounts are never sent to an outside service. The cap covers every draft this month, including ones this user cannot see.
  let why = "";
  if (!set?.ai_enabled || !aiConfig()) why = "AI is off, so this is the standard template.";
  else if (c.private) why = "Private case: the text stays inside the CRM, so this is the standard template.";
  else {
    const { data: spent, error: e } = await createAdminClient().from("ai_drafts").select("cost_usd.sum()").gte("created_at", thisMonth()).maybeSingle();
    const used = e ? await sumCosts() : Number((spent as { sum?: number } | null)?.sum ?? 0);
    if (used + worstCase(JSON.stringify(x).length + 2000) > Number(set.ai_monthly_cap_usd)) why = "This month's AI budget is used up, so this is the standard template.";
  }
  const d = why ? templateDraft(x) : await draftReply(x);
  // Written by the server: the spending cap adds up these costs, so nobody may write their own.
  const { error: insErr } = await createAdminClient().from("ai_drafts").insert({ case_id: id, created_by: s.userId, provider: d.provider, model: d.model, facts: x.facts, body: d.body, input_tokens: d.input_tokens, output_tokens: d.output_tokens, cost_usd: d.cost_usd.toFixed(5) });
  if (insErr) return { error: insErr.message };
  revalidate(...both(id));
  return { ok: why || d.note || "Draft ready to review." };
}
/** Aggregates may be switched off on the API; then the rows are added up here. */
async function sumCosts() {
  const admin = createAdminClient(); let total = 0;
  for (let from = 0; ; from += 1000) {
    const { data, error } = await admin.from("ai_drafts").select("cost_usd").gte("created_at", thisMonth()).order("id").range(from, from + 999);
    if (error) return Infinity;
    total += (data ?? []).reduce((a, r) => a + Number(r.cost_usd), 0);
    if ((data?.length ?? 0) < 1000) return total;
  }
}

export async function decideDraft(draftId: number, caseId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const ok = fd.get("decision") === "approve";
  return rpc("decide_draft", { p_id: draftId, p_approve: ok, p_body: ok ? opt(fd, "body", 8000) : null }, ok ? "Approved. Copy it into your mail program; the CRM does not send it." : "Rejected.", both(caseId));
}

/** Read-only question to the processor (C4b). Works only after the processor confirmed read-only access. */
export async function lookup(caseId: string, programId: string, _p: FormState): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const sb = await createClient();
  const { data: c } = await sb.from("cases").select("merchant_id, identity_status, merchants(mid, program_id)").eq("id", caseId).maybeSingle();
  const m = c?.merchants as unknown as { mid: string; program_id: string } | null;
  if (!m || m.program_id !== programId) return { error: "Case not found." };
  if (c?.identity_status !== "confirmed") return { error: "Confirm who the sender is first." };
  const { data: route } = await sb.from("connection_routes").select("api_status").eq("program_id", programId).maybeSingle();
  if (route?.api_status !== "confirmed" || !lookupReady(programId)) return { error: "This processor has not confirmed read-only access yet." };
  if (!(await allowRate(sb, "lookup", 30, 600))) return { error: "Too many lookups. Wait a few minutes." };
  try {
    const result = await processorLookup(programId, m.mid);
    const { error } = await createAdminClient().from("processor_lookups").insert({ case_id: caseId, program_id: programId, result, created_by: s.userId });
    if (error) return { error: error.message };
  } catch (e) { return { error: e instanceof Error ? e.message : "The lookup failed." }; }
  revalidate(...both(caseId));
  return { ok: "Read from the processor." };
}
