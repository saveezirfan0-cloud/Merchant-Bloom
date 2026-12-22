"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, opt, revalidate, str } from "@/lib/form";
import { isLinkKind, linkHref, splitLink } from "@/lib/links";

const fields = (fd: FormData) => ({
  full_name: str(fd, "full_name", 160), email: opt(fd, "email", 200)?.toLowerCase() ?? null, phone: opt(fd, "phone", 40), street: opt(fd, "street", 200), city: opt(fd, "city", 100),
  state: opt(fd, "state", 2)?.toUpperCase() ?? null, postal_code: opt(fd, "postal_code", 12), notes: opt(fd, "notes", 2000), verification_ref: opt(fd, "verification_ref", 50),
});
const refError = (m: string) => (m.includes("verification_ref") ? "A verification reference looks like VLT-1234. The document itself stays in the vault." : m);

export async function createContact(link: string | null, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const target = link ? splitLink(link) : opt(fd, "link") ? splitLink(str(fd, "link")) : null, sb = await createClient(), row = fields(fd);
  if (row.full_name.length < 2) return { error: "Enter a name." };
  // The id is chosen here so the row can be linked without reading it back first.
  const id = crypto.randomUUID();
  const { error } = await sb.from("contacts").insert({ id, ...row });
  if (error) return { error: refError(error.message) };
  if (target && isLinkKind(target.kind)) {
    const { error: e } = await sb.from("contact_links").insert({ contact_id: id, link_kind: target.kind, link_id: target.id, role: str(fd, "role") || "other" });
    if (e) return { error: `The person was saved but not linked: ${e.message}` };
    revalidate(linkHref(target.kind, target.id));
  }
  revalidate("/contacts");
  return { ok: `${row.full_name} added.` };
}
export async function updateContact(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const { data, error } = await (await createClient()).from("contacts").update({ ...fields(fd), updated_at: new Date().toISOString() }).eq("id", id).select("id");
  if (error) return { error: refError(error.message) };
  if (!data?.length) return { error: "Contact not found." };
  revalidate(`/contacts/${id}`, "/contacts");
  return { ok: "Saved." };
}
export async function archiveContact(id: string, on: boolean, _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  const { data, error } = await (await createClient()).from("contacts").update({ archived_at: on ? new Date().toISOString() : null }).eq("id", id).select("id");
  if (error || !data?.length) return { error: error?.message ?? "Contact not found." };
  revalidate(`/contacts/${id}`, "/contacts");
  return { ok: on ? "Archived. The history stays." : "Back in the list." };
}
export async function linkContact(link: string | null, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const t = splitLink(link ?? str(fd, "link"));
  if (!isLinkKind(t.kind)) return { error: "Choose a record." };
  const contact = str(fd, "contact_id");
  const { error } = await (await createClient()).from("contact_links").insert({ contact_id: contact, link_kind: t.kind, link_id: t.id, role: str(fd, "role") || "other" });
  if (error) return { error: error.code === "23505" ? "That person already has this role here." : error.message };
  revalidate(linkHref(t.kind, t.id), `/contacts/${contact}`);
  return { ok: "Linked." };
}
export async function endLink(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  const { data, error } = await (await createClient()).from("contact_links").update({ effective_to: new Date().toLocaleDateString("sv-SE", { timeZone: "America/New_York" }) }).eq("id", id).select("link_kind, link_id, contact_id");
  if (error || !data?.length) return { error: error?.message ?? "Link not found." };
  revalidate(linkHref(data[0].link_kind, data[0].link_id), `/contacts/${data[0].contact_id}`);
  return { ok: "Ended." };
}
export async function logCommunication(link: string | null, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const t = splitLink(link ?? str(fd, "link"));
  if (!isLinkKind(t.kind)) return { error: "Choose the record this was about." };
  const { error } = await (await createClient()).from("communications").insert({ link_kind: t.kind, link_id: t.id, contact_id: opt(fd, "contact_id"), method: str(fd, "method"), direction: str(fd, "direction") || "out", notes: str(fd, "notes", 4000), follow_up_on: opt(fd, "follow_up_on") });
  if (error) return { error: error.message };
  revalidate(linkHref(t.kind, t.id), "/tasks", "/my-day", "/contacts");
  return { ok: "Saved to the record." };
}
