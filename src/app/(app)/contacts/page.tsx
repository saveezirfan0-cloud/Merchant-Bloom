import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Pager, pageOf } from "@/components/Pager";
import { CONTACT_ROLES } from "@/components/People";
import { Badge, Card, PageHeader, TextLink, button, input } from "@/components/ui";
import { can, kindLabel, like, linkHref, linkNames, options, type LinkKind } from "@/lib/links";
import { createContact } from "./actions";

export const metadata: Metadata = { title: "Contacts" };
const SIZE = 50;

export default async function Contacts({ searchParams }: { searchParams: Promise<{ q?: string; role?: string; archived?: string; page?: string }> }) {
  await requireRole("owner", "staff");
  const sp = await searchParams, page = pageOf(sp.page), sb = await createClient();
  let q = sb.from("contacts").select(`id, full_name, email, phone, city, state, archived_at, contact_links${sp.role ? "!inner" : ""}(link_kind, link_id, role, effective_to)`, { count: "exact" }).is("merged_into", null).order("full_name").range((page - 1) * SIZE, page * SIZE - 1);
  if (sp.q) { const l = like(sp.q); q = q.or(`full_name.ilike.${l},email.ilike.${l},phone.ilike.${l}`); }
  if (sp.role) q = q.eq("contact_links.role", sp.role).is("contact_links.effective_to", null);
  q = sp.archived ? q.not("archived_at", "is", null) : q.is("archived_at", null);
  const [{ data, count }, [edit], accounts, entities, partners] = await Promise.all([q, can("merchants", "edit"), options("merchant", true), options("legal_entity", true), options("iso", true)]);
  type C = { id: string; full_name: string; email: string | null; phone: string | null; city: string | null; state: string | null; contact_links: { link_kind: string; link_id: string; role: string; effective_to: string | null }[] };
  const rows = (data ?? []) as unknown as C[], name = await linkNames(rows.flatMap((c) => c.contact_links.map((l) => ({ kind: l.link_kind, id: l.link_id }))));
  return (
    <>
      <PageHeader title="Contacts" description="One record per person, linked to every account, company, location and partner they deal with. Tax and identity numbers never go here." />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className="lg:col-span-2" title={<form className="flex flex-wrap gap-2"><input name="q" defaultValue={sp.q} placeholder="Name, email or phone" aria-label="Search contacts" className={input + " w-56"} /><Select name="role" ariaLabel="Role" empty="Any role" options={CONTACT_ROLES} defaultValue={sp.role} className="w-36" /><Select name="archived" ariaLabel="Status" empty="Current" options={[["1", "Archived"]]} defaultValue={sp.archived} className="w-32" /><button className={button("secondary")}>Filter</button></form>}>
          <DataTable head={["Person", "Reach them", "Linked to"]} empty="No one matches" rows={rows.map((c) => [
            <TextLink key="n" href={`/contacts/${c.id}`}>{c.full_name}</TextLink>, <div key="r">{c.email ?? "No email"}<Muted>{[c.phone, [c.city, c.state].filter(Boolean).join(", ")].filter(Boolean).join(" · ")}</Muted></div>,
            <div key="l" className="space-y-1">{c.contact_links.filter((l) => !l.effective_to && name(l.link_kind, l.link_id)).slice(0, 4).map((l, i) => <div key={i} className="text-xs"><Badge>{l.role}</Badge> {kindLabel[l.link_kind as LinkKind]}: <TextLink href={linkHref(l.link_kind, l.link_id)}>{name(l.link_kind, l.link_id)}</TextLink></div>)}</div>])} />
          <Pager path="/contacts" query={sp} page={page} size={SIZE} total={count ?? 0} />
        </Card>
        {edit && <Card title="Add a person"><ActionForm action={createContact.bind(null, null)} submit="Add">
          <Field label="Name" name="full_name" required minLength={2} /><div className="grid grid-cols-2 gap-2"><Field label="Email" name="email" type="email" /><Field label="Phone" name="phone" /></div>
          <Field label="Street" name="street" /><div className="grid grid-cols-3 gap-2"><Field label="City" name="city" /><Field label="State" name="state" maxLength={2} /><Field label="ZIP" name="postal_code" /></div>
          <Field label="Linked to"><Select name="link" empty="Link later" options={[...accounts, ...entities, ...partners]} /></Field><Field label="Role"><Select name="role" options={CONTACT_ROLES} defaultValue="primary" /></Field>
          <Field label="Identity check reference" name="verification_ref" placeholder="VLT-1234" hint="The vault reference only" /><Field label="Notes"><textarea name="notes" rows={2} className={input} /></Field>
        </ActionForm></Card>}
      </div>
    </>
  );
}
