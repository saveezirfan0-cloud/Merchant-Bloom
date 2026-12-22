import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { History, People } from "@/components/People";
import { Badge, Card, PageHeader, TextLink, input } from "@/components/ui";
import { dateOnly, words } from "@/lib/format";
import { can, linkNames, options } from "@/lib/links";
import { ENTITY_TYPES } from "@/lib/lists";
import { today } from "@/lib/time";
import { archiveRecord, createSite, mergeSites, setRelationship, updateRecord } from "../../actions";

export const metadata: Metadata = { title: "Company" };
const Address = ({ r }: { r: Record<string, string | null> }) => <><Field label="Street" name="street" defaultValue={r.street ?? ""} /><div className="grid grid-cols-3 gap-2"><Field label="City" name="city" defaultValue={r.city ?? ""} /><Field label="State" name="state" maxLength={2} defaultValue={r.state ?? ""} /><Field label="ZIP" name="postal_code" defaultValue={r.postal_code ?? ""} /></div></>;

export default async function CompanyRecord({ params }: { params: Promise<{ kind: string; id: string }> }) {
  const s = await requireRole("owner", "staff");
  const { kind, id } = await params;
  if (kind !== "group" && kind !== "entity" && kind !== "site") notFound();
  const sb = await createClient(), { data: r } = await sb.from({ group: "merchant_groups", entity: "legal_entities", site: "sites" }[kind]).select("*").eq("id", id).maybeSingle();
  if (!r) notFound();
  const path = `/companies/${kind}/${id}`, open = (k: string, side: "child_id" | "parent_id", ids = [id]) => sb.from("relationship_periods").select("child_id, parent_id, effective_from").eq("kind", k).in(side, ids).is("effective_to", null);
  const ents = kind === "group" ? ((await open("entity_group", "parent_id")).data ?? []).map((x) => x.child_id as string) : kind === "entity" ? [id] : [];
  const [{ data: siteRel }, { data: parent }, [edit]] = await Promise.all([ents.length ? open("site_entity", "parent_id", ents) : Promise.resolve({ data: [] }), kind === "group" ? Promise.resolve({ data: [] }) : open(kind === "entity" ? "entity_group" : "site_entity", "child_id"), can("merchants", "edit")]);
  const siteIds = (siteRel ?? []).map((x) => x.child_id as string), accSel = sb.from("merchants").select("id, mid, dba_name, processor, status, live_since, closed_on, site_id, legal_entity_id").is("merged_into", null).order("dba_name");
  const [{ data: sites }, { data: accounts }, { data: apps }, { data: owners }, parents, otherSites] = await Promise.all([
    siteIds.length ? sb.from("sites").select("id, name, street, city, state").in("id", siteIds).order("name") : Promise.resolve({ data: [] }),
    kind === "site" ? accSel.eq("site_id", id) : ents.length ? accSel.in("legal_entity_id", ents) : Promise.resolve({ data: [] }),
    kind === "site" ? sb.from("application_list").select("id, ref, dba_name, bucket, status_on").eq("site_id", id) : ents.length ? sb.from("application_list").select("id, ref, dba_name, bucket, status_on").in("legal_entity_id", ents) : Promise.resolve({ data: [] }),
    kind === "entity" ? sb.from("business_owners").select("id, full_name, ownership_pct, email").eq("legal_entity_id", id).order("ownership_pct", { ascending: false }) : Promise.resolve({ data: [] }),
    kind === "group" ? Promise.resolve([]) : options(kind === "entity" ? "group" : "legal_entity"), kind === "site" && s.isOwner ? options("site") : Promise.resolve([])]);
  const name = await linkNames([...(parent ?? []).map((p) => ({ kind: kind === "entity" ? "group" : "legal_entity", id: p.parent_id })), ...ents.map((e) => ({ kind: "legal_entity", id: e }))]);
  const up = (parent ?? [])[0], upKind = kind === "entity" ? "group" : "legal_entity", canMove = edit && (kind === "entity" || s.isOwner), linkKind = kind === "entity" ? "legal_entity" as const : kind;
  return (
    <>
      <PageHeader eyebrow={<TextLink href={`/companies?view=${kind}`}>← {kind === "group" ? "Groups" : kind === "entity" ? "Companies" : "Locations"}</TextLink>} title={r.legal_name ?? r.name}
        description={<>{kind === "group" ? r.notes || "Merchant group" : [ENTITY_TYPES.find((t) => t[0] === r.entity_type)?.[1], r.street, r.city, r.state, r.postal_code].filter(Boolean).join(", ") || "No address yet"} {r.archived_at && <Badge>archived</Badge>} {r.is_po_box && <Badge tone="amber">PO box</Badge>}</>}
        actions={s.isOwner && <ActionForm action={archiveRecord.bind(null, kind, id, !r.archived_at)} submit={r.archived_at ? "Restore" : "Archive"} variant="secondary" confirm={r.archived_at ? undefined : "Archive this record? Accounts and history stay."} />} />
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          {kind === "group" && <Card title="Companies in this group" padded={false}><DataTable head={["Company"]} empty="No company linked yet" rows={ents.map((e) => [<TextLink key="e" href={`/companies/entity/${e}`}>{name("legal_entity", e) ?? "A record you cannot open"}</TextLink>])} /></Card>}
          {kind !== "site" && <Card title="Locations" padded={false}><DataTable head={["Location", "Address"]} empty="No location yet" rows={(sites ?? []).map((x) => [<TextLink key="n" href={`/companies/site/${x.id}`}>{x.name}</TextLink>, [x.street, x.city, x.state].filter(Boolean).join(", ") || "—"])} /></Card>}
          <Card title="Accounts" description="Each MID is counted once." padded={false}><DataTable head={["Account", "Processor", "State"]} empty="No account yet" rows={(accounts ?? []).map((m) => [<div key="n"><TextLink href={`/merchants/${m.id}`}>{m.dba_name}</TextLink><Muted>{m.mid}</Muted></div>, m.processor ?? "—", m.closed_on ? <Badge key="s" tone="red">closed {dateOnly(m.closed_on)}</Badge> : m.live_since ? <Badge key="s" tone="green">live since {dateOnly(m.live_since)}</Badge> : <Badge key="s" tone="amber">{m.status === "active" ? "activity not verified" : "not live yet"}</Badge>])} /></Card>
          <Card title="Applications" padded={false}><DataTable head={["Application", "Stage", "Since"]} empty="No application yet" rows={(apps ?? []).map((a) => [<div key="n"><TextLink href={`/applications/${a.id}`}>{a.ref}</TextLink> {a.dba_name}</div>, words(a.bucket), dateOnly(a.status_on)])} /></Card>
          {kind === "entity" && !!owners?.length && <Card title="Owners" padded={false}><DataTable head={["Name", ">Share"]} rows={owners.map((o) => [<div key="n">{o.full_name}<Muted>{o.email}</Muted></div>, o.ownership_pct === null ? "—" : `${Number(o.ownership_pct)}%`])} /></Card>}
          <People kind={linkKind} id={id} />
        </div>
        <div className="space-y-6">
          {kind !== "group" && <Card title={kind === "entity" ? "Group" : "Company that owns it"}>
            <div className="text-sm">{up ? <TextLink href={`/companies/${kind === "entity" ? "group" : "entity"}/${up.parent_id}`}>{name(upKind, up.parent_id) ?? "A record you cannot open"}</TextLink> : "None"}{up && <Muted>Since {dateOnly(up.effective_from)}</Muted>}</div>
            {canMove && <details className="mt-3"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Change from a date</summary><ActionForm action={setRelationship.bind(null, kind === "entity" ? "entity_group" : "site_entity", id, path)} submit="Record the change" variant="secondary" className="mt-2"><Field label={kind === "entity" ? "Group" : "Company"}><Select name="parent" empty="None" options={parents} /></Field><Field label="Takes effect" type="date" name="effective" required defaultValue={today()} /><Field label="Reason" name="reason" required minLength={3} /></ActionForm></details>}
            {kind === "site" && !s.isOwner && <Muted>Only the owner can move a location to another company.</Muted>}
          </Card>}
          {edit && <Card title="Details"><ActionForm action={updateRecord.bind(null, kind, id)} resetOnOk={false}>
            {kind === "entity" ? <><Field label="Legal name" name="legal_name" required defaultValue={r.legal_name} /><Field label="Type"><Select name="entity_type" empty="Not known yet" options={ENTITY_TYPES} defaultValue={r.entity_type} /></Field><Address r={r} /><Field label="Website" name="website" defaultValue={r.website ?? ""} /></>
              : kind === "site" ? <><Field label="Name" name="name" required defaultValue={r.name} /><Address r={r} /><div className="grid grid-cols-2 gap-2"><Field label="Phone" name="phone" defaultValue={r.phone ?? ""} /><Field label="Fax (optional)" name="fax" defaultValue={r.fax ?? ""} /></div><Field label="Email" name="email" type="email" defaultValue={r.email ?? ""} /><Field label="Website" name="website" defaultValue={r.website ?? ""} /></>
              : <><Field label="Name" name="name" required defaultValue={r.name} /><Field label="Notes"><textarea name="notes" rows={3} defaultValue={r.notes ?? ""} className={input} /></Field></>}
          </ActionForm></Card>}
          {edit && kind === "entity" && <Card title="Add a location"><ActionForm action={createSite.bind(null, id)} submit="Add location" variant="secondary"><Field label="Name" name="name" required /><Address r={{}} /><div className="grid grid-cols-2 gap-2"><Field label="Phone" name="phone" /><Field label="Fax (optional)" name="fax" /></div><Check name="separate">Another location already uses this address, and this one is separate</Check></ActionForm></Card>}
          {kind === "site" && s.isOwner && <Card title="Merge a duplicate" description="Moves the other record's accounts here. Nothing is deleted."><ActionForm action={mergeSites.bind(null, id)} submit="Merge into this location" variant="danger" confirm="Merge the other location into this one?"><Field label="Duplicate"><Select name="drop" required empty="Choose…" options={otherSites.filter((o) => o[0] !== id)} /></Field><Field label="Reason" name="reason" required minLength={3} /></ActionForm></Card>}
          <History refs={kind === "group" ? [{ kind: "entity_group", side: "parent", id, parent: "group", child: "legal_entity" }] : kind === "entity" ? [{ kind: "entity_group", side: "child", id, parent: "group", child: "legal_entity" }, { kind: "site_entity", side: "parent", id, parent: "legal_entity", child: "site" }, { kind: "account_entity", side: "parent", id, parent: "legal_entity", child: "merchant" }]
            : [{ kind: "site_entity", side: "child", id, parent: "legal_entity", child: "site" }, { kind: "account_site", side: "parent", id, parent: "site", child: "merchant" }]} />
        </div>
      </div>
    </>
  );
}
