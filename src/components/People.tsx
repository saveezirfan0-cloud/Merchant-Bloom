import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Field, Muted, Select } from "@/components/fields";
import { Badge, Card, TextLink, input } from "@/components/ui";
import { dateOnly, dateTime, words } from "@/lib/format";
import { can, kindLabel, linkHref, linkNames, type LinkKind } from "@/lib/links";
import { team } from "@/lib/people";
import { createContact, endLink, linkContact, logCommunication } from "@/app/(app)/contacts/actions";

export const CONTACT_ROLES = ["primary", "secondary", "owner", "signer", "manager", "accountant", "bookkeeper", "billing", "applicant", "other"] as const;
export const METHODS = ["call", "email", "text", "meeting", "visit", "note"] as const;

/** People linked to one record, and what was said to them. */
export async function People({ kind, id, address }: { kind: LinkKind; id: string; address?: string }) {
  const sb = await createClient();
  const [{ data: links }, { data: log }, { data: all }, people, [edit]] = await Promise.all([
    sb.from("contact_links").select("id, role, effective_from, effective_to, contacts(id, full_name, email, phone)").eq("link_kind", kind).eq("link_id", id).order("effective_from"),
    sb.from("communications").select("id, method, direction, happened_at, notes, follow_up_on, actor, contacts(full_name)").eq("link_kind", kind).eq("link_id", id).order("happened_at", { ascending: false }).limit(15),
    sb.from("contacts").select("id, full_name, email").is("archived_at", null).is("merged_into", null).order("full_name").limit(500), team(), can("merchants", "edit"),
  ]);
  type L = { id: string; role: string; effective_from: string; effective_to: string | null; contacts: { id: string; full_name: string; email: string | null; phone: string | null } | null };
  const rows = ((links ?? []) as unknown as L[]).filter((l) => l.contacts), now = rows.filter((l) => !l.effective_to), past = rows.filter((l) => l.effective_to);
  return (
    <>
      <Card title="People" description={address}>
        <ul className="space-y-2 text-sm">
          {now.map((l) => (
            <li key={l.id} className="flex items-start justify-between gap-2">
              <div><TextLink href={`/contacts/${l.contacts!.id}`}>{l.contacts!.full_name}</TextLink> <Badge>{l.role}</Badge><Muted>{[l.contacts!.email, l.contacts!.phone].filter(Boolean).join(" · ") || "No contact details"}</Muted></div>
              {edit && <ActionForm action={endLink.bind(null, l.id)} submit="End" variant="ghost" confirm={`End this role for ${l.contacts!.full_name}? The history stays.`} />}
            </li>
          ))}
          {!now.length && <li className="text-slate-500">No one linked yet.</li>}
        </ul>
        {!!past.length && <details className="mt-3 text-xs text-slate-500"><summary className="cursor-pointer">Earlier roles ({past.length})</summary><ul className="mt-1 space-y-1">{past.map((l) => <li key={l.id}>{l.contacts!.full_name}, {l.role}, {dateOnly(l.effective_from)} to {dateOnly(l.effective_to)}</li>)}</ul></details>}
        {edit && <div className="mt-4 space-y-2 border-t border-slate-100 pt-3">
          <details><summary className="cursor-pointer text-xs font-medium text-emerald-700">Add a person</summary>
            <ActionForm action={createContact.bind(null, `${kind}:${id}`)} submit="Add" variant="secondary" className="mt-2">
              <Field label="Name" name="full_name" required minLength={2} /><Field label="Role"><Select name="role" options={CONTACT_ROLES} defaultValue="primary" /></Field>
              <div className="grid grid-cols-2 gap-2"><Field label="Email" name="email" type="email" /><Field label="Phone" name="phone" /></div>
            </ActionForm></details>
          <details><summary className="cursor-pointer text-xs font-medium text-emerald-700">Link someone already on file</summary>
            <ActionForm action={linkContact.bind(null, `${kind}:${id}`)} submit="Link" variant="secondary" className="mt-2">
              <Field label="Person"><Select name="contact_id" required empty="Choose…" options={(all ?? []).map((c) => [c.id, [c.full_name, c.email].filter(Boolean).join(" · ")] as const)} /></Field><Field label="Role"><Select name="role" options={CONTACT_ROLES} defaultValue="primary" /></Field>
            </ActionForm></details>
        </div>}
      </Card>
      <Card title="Calls and messages" description="Kept as a record. Entries cannot be changed.">
        {edit && <details className="mb-4" open={!log?.length}><summary className="cursor-pointer text-xs font-medium text-emerald-700">Log a contact</summary>
          <ActionForm action={logCommunication.bind(null, `${kind}:${id}`)} submit="Save to the record" variant="secondary" className="mt-2">
            <div className="grid grid-cols-2 gap-2"><Field label="How"><Select name="method" options={METHODS} defaultValue="call" /></Field><Field label="Direction"><Select name="direction" options={[["out", "We contacted them"], ["in", "They contacted us"]]} defaultValue="out" /></Field></div>
            <Field label="With"><Select name="contact_id" empty="Not recorded" options={now.map((l) => [l.contacts!.id, l.contacts!.full_name] as const)} /></Field>
            <Field label="What was said"><textarea name="notes" required minLength={2} rows={3} className={input} /></Field>
            <Field label="Follow up on" type="date" name="follow_up_on" hint="Creates a task for you" />
          </ActionForm></details>}
        <ul className="space-y-3 text-sm">{((log ?? []) as unknown as { id: number; method: string; direction: string; happened_at: string; notes: string; follow_up_on: string | null; actor: string | null; contacts: { full_name: string } | null }[]).map((c) => (
          <li key={c.id}><div className="flex flex-wrap items-center gap-2"><Badge tone={c.direction === "in" ? "blue" : "gray"}>{words(c.method)} {c.direction === "in" ? "in" : "out"}</Badge><span className="text-xs text-slate-500">{dateTime(c.happened_at)} · {people.name(c.actor)}{c.contacts ? ` with ${c.contacts.full_name}` : ""}</span></div><p className="mt-1 whitespace-pre-wrap text-slate-700">{c.notes}</p>{c.follow_up_on && <Muted>Follow-up task due {dateOnly(c.follow_up_on)}</Muted>}</li>))}
          {!log?.length && <li className="text-slate-500">Nothing logged yet.</li>}</ul>
      </Card>
    </>
  );
}
/** Current and past parents of one record, oldest first. */
export async function History({ refs, title = "Relationship history" }: { refs: { kind: string; side: "child" | "parent"; id: string; parent: LinkKind | "staff"; child: LinkKind }[]; title?: string }) {
  const sb = await createClient();
  const got = await Promise.all(refs.map(async (r) => ((await sb.from("relationship_periods").select("id, child_id, parent_id, effective_from, effective_to, reason").eq("kind", r.kind).eq(`${r.side}_id`, r.id).order("effective_from")).data ?? []).map((p) => { const k = r.side === "child" ? r.parent : r.child; return { ...p, k, other: (r.side === "child" ? p.parent_id : p.child_id) as string }; })));
  const all = got.flat(), name = await linkNames(all.map((x) => ({ kind: x.k, id: x.other })));
  if (!all.length) return null;
  return <Card title={title}><ul className="space-y-2 text-sm">{all.map((p) => <li key={p.id}><div>{p.k === "staff" ? "Team member" : <>{kindLabel[p.k]}: {name(p.k, p.other) ? <TextLink href={linkHref(p.k, p.other)}>{name(p.k, p.other)}</TextLink> : "a record you cannot open"}</>}</div><Muted>{dateOnly(p.effective_from)} to {p.effective_to ? dateOnly(p.effective_to) : "today"}{p.reason ? ` · ${p.reason}` : ""}</Muted></li>)}</ul></Card>;
}
