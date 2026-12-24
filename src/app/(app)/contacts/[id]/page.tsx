import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { CONTACT_ROLES, METHODS } from "@/components/People";
import { Badge, Card, PageHeader, TextLink, input } from "@/components/ui";
import { dateOnly, dateTime, words } from "@/lib/format";
import { can, kindLabel, linkHref, linkNames, options, type LinkKind } from "@/lib/links";
import { team } from "@/lib/people";
import { archiveContact, endLink, linkContact, logCommunication, updateContact } from "../actions";

export const metadata: Metadata = { title: "Contact" };

export default async function Contact({ params }: { params: Promise<{ id: string }> }) {
  await requireRole("owner", "staff");
  const { id } = await params, sb = await createClient();
  const { data: c } = await sb.from("contacts").select("*").eq("id", id).maybeSingle();
  if (!c) notFound();
  const [{ data: links }, { data: log }, people, [edit], ...lists] = await Promise.all([
    sb.from("contact_links").select("id, link_kind, link_id, role, effective_from, effective_to").eq("contact_id", id).order("effective_from"),
    sb.from("communications").select("id, link_kind, link_id, method, direction, happened_at, notes, actor").eq("contact_id", id).order("happened_at", { ascending: false }).limit(50), team(), can("merchants", "edit"),
    options("merchant", true), options("legal_entity", true), options("site", true), options("group", true), options("lead", true), options("application", true), options("iso", true), options("referral", true)]);
  const name = await linkNames([...(links ?? []), ...(log ?? [])].map((l) => ({ kind: l.link_kind, id: l.link_id }))), current = (links ?? []).filter((l) => !l.effective_to);
  const at = (l: { link_kind: string; link_id: string }) => <>{kindLabel[l.link_kind as LinkKind]}: <TextLink href={linkHref(l.link_kind, l.link_id)}>{name(l.link_kind, l.link_id) ?? "open"}</TextLink></>;
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/contacts">← Contacts</TextLink>} title={c.full_name} description={<>{[c.email, c.phone].filter(Boolean).join(" · ") || "No contact details"} {c.archived_at && <Badge>archived</Badge>}</>}
        actions={edit && <ActionForm action={archiveContact.bind(null, id, !c.archived_at)} submit={c.archived_at ? "Bring back" : "Archive"} variant="secondary" />} />
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          <Card title="Linked records" padded={false}><DataTable head={["Record", "Role", "Dates", ""]} empty="Not linked to anything" rowKeys={(links ?? []).map((l) => l.id)} rows={(links ?? []).map((l) => [<span key="r">{at(l)}</span>, <Badge key="b">{l.role}</Badge>, <span key="d" className="text-xs">{dateOnly(l.effective_from)} to {l.effective_to ? dateOnly(l.effective_to) : "today"}</span>, edit && !l.effective_to ? <ActionForm key="e" action={endLink.bind(null, l.id)} submit="End" variant="ghost" /> : null])} /></Card>
          <Card title="Calls and messages"><ul className="space-y-4 text-sm">{(log ?? []).map((m) => <li key={m.id}><div className="flex flex-wrap items-center gap-2"><Badge tone={m.direction === "in" ? "blue" : "gray"}>{words(m.method)} {m.direction === "in" ? "in" : "out"}</Badge><span className="text-xs text-slate-500">{dateTime(m.happened_at)} · {people.name(m.actor)}</span></div><p className="mt-1 whitespace-pre-wrap">{m.notes}</p><Muted>{at(m)}</Muted></li>)}{!log?.length && <li className="text-slate-500">Nothing logged yet.</li>}</ul>
            {edit && !!current.length && <ActionForm action={logCommunication.bind(null, null)} submit="Save to the record" variant="secondary" className="mt-5 border-t border-slate-100 pt-4">
              <input type="hidden" name="contact_id" value={id} /><div className="grid gap-2 sm:grid-cols-3"><Field label="About"><Select name="link" required options={current.map((l) => [`${l.link_kind}:${l.link_id}`, `${name(l.link_kind, l.link_id) ?? "Record"} (${kindLabel[l.link_kind as LinkKind].toLowerCase()})`] as const)} defaultValue={`${current[0].link_kind}:${current[0].link_id}`} /></Field><Field label="How"><Select name="method" options={METHODS} defaultValue="call" /></Field><Field label="Follow up on" type="date" name="follow_up_on" /></div>
              <Field label="What was said"><textarea name="notes" required minLength={2} rows={3} className={input} /></Field></ActionForm>}</Card>
        </div>
        {edit && <div className="space-y-6">
          <Card title="Details"><ActionForm action={updateContact.bind(null, id)} resetOnOk={false}>
            <Field label="Name" name="full_name" required defaultValue={c.full_name} /><Field label="Email" name="email" type="email" defaultValue={c.email ?? ""} /><Field label="Phone" name="phone" defaultValue={c.phone ?? ""} /><Field label="Street" name="street" defaultValue={c.street ?? ""} />
            <div className="grid grid-cols-3 gap-2"><Field label="City" name="city" defaultValue={c.city ?? ""} /><Field label="State" name="state" maxLength={2} defaultValue={c.state ?? ""} /><Field label="ZIP" name="postal_code" defaultValue={c.postal_code ?? ""} /></div>
            <Field label="Identity check reference" name="verification_ref" defaultValue={c.verification_ref ?? ""} hint="The vault reference only, never the number" /><Field label="Notes"><textarea name="notes" rows={3} defaultValue={c.notes ?? ""} className={input} /></Field></ActionForm></Card>
          <Card title="Link to another record"><ActionForm action={linkContact.bind(null, null)} submit="Link" variant="secondary"><input type="hidden" name="contact_id" value={id} /><Field label="Record"><Select name="link" required empty="Choose…" options={lists.flat()} /></Field><Field label="Role"><Select name="role" options={CONTACT_ROLES} defaultValue="primary" /></Field></ActionForm></Card>
        </div>}
      </div>
    </>
  );
}
