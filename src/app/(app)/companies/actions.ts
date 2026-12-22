"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, opt, revalidate, rpc, str } from "@/lib/form";

export async function createGroup(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const { error } = await (await createClient()).from("merchant_groups").insert({ name: str(fd, "name", 160), notes: opt(fd, "notes"), private: s.isPrivateOwner && fd.get("private") === "on" });
  if (error) return { error: error.message };
  revalidate("/companies");
  return { ok: "Group created." };
}
const entity = (fd: FormData) => ({ legal_name: str(fd, "legal_name", 200), entity_type: opt(fd, "entity_type"), street: opt(fd, "street", 200), city: opt(fd, "city", 100), state: opt(fd, "state", 2)?.toUpperCase() ?? null, postal_code: opt(fd, "postal_code", 12), website: opt(fd, "website", 200) });
export async function createEntity(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const row = entity(fd), sb = await createClient();
  if (row.legal_name.length < 2) return { error: "Enter the legal name." };
  const { data: same } = await sb.from("legal_entities").select("id").ilike("legal_name", row.legal_name.replace(/[%_\\]/g, "\\$&")).limit(1);
  if (same?.length && fd.get("separate") !== "on") return { error: "A company with this legal name is already on file. Open it, or tick that this is a separate company." };
  const { error } = await sb.from("legal_entities").insert({ ...row, private: s.isPrivateOwner && fd.get("private") === "on" });
  if (error) return { error: error.message };
  revalidate("/companies");
  return { ok: "Company created." };
}
export async function updateRecord(kind: "group" | "entity" | "site", id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const row = kind === "entity" ? entity(fd) : kind === "group" ? { name: str(fd, "name", 160), notes: opt(fd, "notes") }
    : { name: str(fd, "name", 160), street: opt(fd, "street", 200), city: opt(fd, "city", 100), state: opt(fd, "state", 2)?.toUpperCase() ?? null, postal_code: opt(fd, "postal_code", 12), phone: opt(fd, "phone", 40), fax: opt(fd, "fax", 40), email: opt(fd, "email", 200), website: opt(fd, "website", 200) };
  const { data, error } = await (await createClient()).from({ group: "merchant_groups", entity: "legal_entities", site: "sites" }[kind]).update(row).eq("id", id).select("id");
  if (error || !data?.length) return { error: error?.message ?? "Record not found." };
  revalidate(`/companies/${kind}/${id}`, "/companies");
  return { ok: "Saved." };
}
export async function createSite(entityId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const site = Object.fromEntries(["name", "street", "city", "state", "postal_code", "phone", "fax", "email", "website"].map((k) => [k, str(fd, k, 200)]));
  return rpc("create_site", { p_entity: entityId, p_site: site, p_separate: fd.get("separate") === "on" }, (d) => ((d as { existing: boolean }).existing ? "That location is already on file." : "Location added."), [`/companies/entity/${entityId}`, "/companies"]);
}
/** One dated relationship. The database keeps the earlier one and refuses overlaps and loops. */
export async function setRelationship(kind: string, child: string, path: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("set_relationship", { p_kind: kind, p_child: child, p_parent: opt(fd, "parent"), p_effective: opt(fd, "effective"), p_reason: str(fd, "reason", 300) }, "Recorded. The earlier relationship stays in the history.", [path, "/companies", "/partners/tree"]);
}
export async function mergeSites(keep: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("merge_sites", { p_keep: keep, p_drop: str(fd, "drop"), p_reason: str(fd, "reason", 300) }, "Merged. Accounts moved here; the other record stays in the history.", [`/companies/site/${keep}`, "/companies"]);
}
export async function archiveRecord(kind: "group" | "entity" | "site", id: string, on: boolean, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  const { data, error } = await (await createClient()).from({ group: "merchant_groups", entity: "legal_entities", site: "sites" }[kind]).update({ archived_at: on ? new Date().toISOString() : null }).eq("id", id).select("id");
  if (error || !data?.length) return { error: error?.message ?? "Record not found." };
  revalidate(`/companies/${kind}/${id}`, "/companies");
  return { ok: on ? "Archived." : "Restored." };
}
