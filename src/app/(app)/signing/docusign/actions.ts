"use server";
import { redirect } from "next/navigation";
import { requirePrivateOwner, requireRole } from "@/lib/auth";
import { env } from "@/lib/env";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { type FormState, badNumber, num, opt, revalidate, rows, rpc, str } from "@/lib/form";
import { splitLink } from "@/lib/links";
import { applyChange, docusignReady, resendPackage, sendEnvelope, voidPackage } from "@/lib/server/docusign";

const here = (id: string) => ["/signing/docusign", `/signing/docusign/${id}`];

export async function savePackage(id: string | null, templates: string[], _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const { kind, id: linkId } = splitLink(str(fd, "link"));
  const documents = templates.map((template_id, i) => ({ template_id, title: str(fd, `title:${i}`, 200), prefill: Object.fromEntries([...fd.keys()].filter((k) => k.startsWith(`d:${i}:`)).map((k) => [k.slice(`d:${i}:`.length), str(fd, k, 500)]).filter(([, v]) => v)) }));
  const recipients = rows(fd, "recipients").filter((r) => r.name || r.email).map((r) => ({ name: String(r.name), email: String(r.email), role: String(r.role), routing: String(r.routing || "1"), ...(templates.length > 1 ? { documents: templates.flatMap((_t, i) => (r[`sees${i + 1}`] ? [i + 1] : [])) } : {}) }));
  const r = await rpc("ds_save", { p: { id: id ?? "", title: str(fd, "title", 100), link_kind: kind, link_id: linkId, message: str(fd, "message", 1000), expires_on: str(fd, "expires_on"), remind_days: str(fd, "remind_days"), renews_on: str(fd, "renews_on"), replaces_id: str(fd, "replaces_id"), documents, recipients } }, "Saved.", ["/signing/docusign"]);
  if (r.error) return r;
  redirect(`/signing/docusign/${r.data}`);
}
export async function submitPackage(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("ds_submit", { p_id: id }, (d) => (d === "ready" ? "Ready to send." : "The designated owner has been asked to approve it."), here(id));
}
export async function approvePackage(id: string, hash: string, _p: FormState): Promise<FormState> {
  await requirePrivateOwner();
  return rpc("ds_approve", { p_id: id, p_hash: hash }, "Approved exactly as shown. Any change needs a new approval.", here(id));
}
/** The database reserves the send first, so two clicks or two people cannot send the same package twice. */
export async function sendPackage(id: string, hash: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  if (!docusignReady() || !env.hasServiceRoleKey()) return { error: "DocuSign is not connected yet. Nothing was sent." };
  const r = await rpc("ds_begin_send", { p_id: id, p_hash: hash, p_accept_unknown: fd.get("accept_unknown") === "on" }, "Started.", here(id));
  if (r.error) return r;
  if (!(r.data as { go: boolean }).go) return { ok: "This package was already sent." };
  const s = await sendEnvelope(createAdminClient(), id);
  revalidate(...here(id));
  return s.ok ? { ok: s.message } : { error: s.message };
}
export async function changeSent(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  if (!docusignReady() || !env.hasServiceRoleKey()) return { error: "DocuSign is not connected yet." };
  const action = str(fd, "action") === "void" ? "void" : "resend", reason = str(fd, "reason", 200);
  const r = await rpc("ds_authorize", { p_id: id, p_action: action, p_reason: reason }, "ok", here(id));
  if (r.error) return r;
  const done = await (action === "void" ? voidPackage(createAdminClient(), id) : resendPackage(createAdminClient(), id, reason));
  revalidate(...here(id));
  return done.ok ? { ok: done.message } : { error: done.message };
}
/** Corrects a person or the expiry date of a request that is out. The database decides whether it needs approval first. */
export async function correctSent(id: string, position: number | null, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  if (!docusignReady() || !env.hasServiceRoleKey()) return { error: "DocuSign is not connected yet. Nothing was changed." };
  const change = position === null ? { kind: "expiry", expires_on: str(fd, "expires_on") } : { kind: "person", position, name: str(fd, "name", 100), email: str(fd, "email", 200) };
  return carryOut(id, await rpc("ds_change", { p_id: id, p: { ...change, reason: str(fd, "reason", 200) } }, "The designated owner has been asked to approve the correction.", here(id)));
}
export async function decideCorrection(id: string, change: number, ok: boolean, _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  if (ok && (!docusignReady() || !env.hasServiceRoleKey())) return { error: "DocuSign is not connected yet. Nothing was changed." };
  return carryOut(id, await rpc("ds_decide_change", { p_change: change, p_ok: ok }, "The correction was dropped.", here(id)));
}
async function carryOut(id: string, r: FormState): Promise<FormState> {
  const a = r.data as { go: boolean; id: number } | undefined;
  if (r.error || !a?.go) return r;
  const done = await applyChange(createAdminClient(), a.id);
  revalidate(...here(id));
  return done.ok ? { ok: done.message } : { error: done.message };
}
export async function saveDsTemplate(_p: FormState, fd: FormData): Promise<FormState> {
  await requirePrivateOwner();
  const fields = rows(fd, "fields").filter((r) => r.key).map((r) => ({ key: String(r.key).trim(), label: String(r.label || r.key).trim(), required: Boolean(r.required) }));
  return rpc("save_ds_template", { p: { name: str(fd, "name", 160), kind: str(fd, "kind"), external_id: str(fd, "external_id", 100), sensitive: fd.get("sensitive") === "on", needs_company_signer: fd.get("needs_company_signer") === "on", fields } }, "Saved as the current version.", ["/signing/docusign/templates"]);
}
export async function saveDsSettings(_p: FormState, fd: FormData): Promise<FormState> {
  await requirePrivateOwner();
  const bad = badNumber(fd, "allowance", "used", "warn_at");
  if (bad) return { error: bad };
  const { data, error } = await (await createClient()).from("ds_settings").update({ environment: str(fd, "environment"), account_ref: opt(fd, "account_ref", 80), enabled: fd.get("enabled") === "on", allowance: num(fd, "allowance"), used: num(fd, "used") ?? 0, period_start: opt(fd, "period_start"), warn_at: num(fd, "warn_at") ?? 5, overage_approved_until: opt(fd, "overage_approved_until") }).eq("id", true).select("id");
  if (error || !data?.length) return { error: error?.message ?? "Not allowed." };
  revalidate("/signing/docusign", "/signing/docusign/templates");
  return { ok: "Saved." };
}
