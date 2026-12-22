import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { Pager, pageOf } from "@/components/Pager";
import { Badge, Card, PageHeader, TextLink, button, cx, input } from "@/components/ui";
import { can, like } from "@/lib/links";
import { ENTITY_TYPES } from "@/lib/lists";
import { createEntity, createGroup } from "./actions";

export const metadata: Metadata = { title: "Companies" };
const SIZE = 50, VIEWS = [["entity", "Companies"], ["site", "Locations"], ["group", "Groups"]] as const;

export default async function Companies({ searchParams }: { searchParams: Promise<{ view?: string; q?: string; page?: string; archived?: string }> }) {
  const s = await requireRole("owner", "staff");
  const sp = await searchParams, view = VIEWS.some((v) => v[0] === sp.view) ? sp.view! : "entity", page = pageOf(sp.page), sb = await createClient(), from = (page - 1) * SIZE;
  const col = view === "entity" ? "legal_name" : "name";
  let q = sb.from(view === "entity" ? "legal_entities" : view === "site" ? "sites" : "merchant_groups").select(view === "entity" ? "id, legal_name, entity_type, city, state, archived_at" : view === "site" ? "id, name, street, city, state, archived_at, merged_into" : "id, name, notes, private, archived_at", { count: "exact" }).order(col).order("id").range(from, from + SIZE - 1);
  if (sp.q) q = q.ilike(col, like(sp.q));
  if (view === "site") q = q.is("merged_into", null);
  q = sp.archived ? q.not("archived_at", "is", null) : q.is("archived_at", null);
  const [{ data, count }, [edit]] = await Promise.all([q, can("merchants", "edit")]);
  const rows = (data ?? []) as unknown as Record<string, string | null>[], ids = rows.map((r) => r.id!);
  const [{ data: rel }, { data: acc }] = ids.length ? await Promise.all([
    sb.from("relationship_periods").select("kind, child_id, parent_id").in(view === "group" ? "parent_id" : view === "site" ? "child_id" : "parent_id", ids).in("kind", ["entity_group", "site_entity"]).is("effective_to", null),
    view === "group" ? Promise.resolve({ data: [] }) : sb.from("merchants").select("id, dba_name, legal_entity_id, site_id").in(view === "site" ? "site_id" : "legal_entity_id", ids).is("merged_into", null)]) : [{ data: [] }, { data: [] }];
  const accounts = (id: string) => ((acc ?? []) as { dba_name: string; legal_entity_id: string; site_id: string }[]).filter((m) => (view === "site" ? m.site_id : m.legal_entity_id) === id);
  const parts = (id: string, k: string) => (rel ?? []).filter((r) => r.kind === k && r.parent_id === id).length;
  return (
    <>
      <PageHeader title="Companies" description="A group holds companies, a company holds locations, and each account (MID) belongs to one company and one location. Every change is dated." />
      <div className="mb-4 flex flex-wrap gap-2">{VIEWS.map(([v, l]) => <Link key={v} href={`/companies?view=${v}`} aria-current={v === view ? "page" : undefined} className={cx(button(v === view ? "primary" : "secondary"))}>{l}</Link>)}</div>
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className={edit ? "lg:col-span-2" : "lg:col-span-3"} title={<form className="flex flex-wrap gap-2"><input type="hidden" name="view" value={view} /><input name="q" defaultValue={sp.q} placeholder="Search by name" aria-label="Search by name" className={input + " w-64"} /><Select name="archived" ariaLabel="Status" empty="Current" options={[["1", "Archived"]]} defaultValue={sp.archived} className="w-32" /><button className={button("secondary")}>Filter</button></form>}>
          <DataTable empty="Nothing matches" head={view === "entity" ? ["Company", "Type", ">Locations", ">Accounts"] : view === "site" ? ["Location", "Address", ">Accounts"] : ["Group", "Notes", ">Companies"]} rows={rows.map((r) => {
            const link = <TextLink key="n" href={`/companies/${view}/${r.id}`}>{r[col]}</TextLink>;
            if (view === "group") return [<div key="n">{link} {r.private && <Badge tone="violet">private</Badge>}</div>, <Muted key="o">{r.notes}</Muted>, parts(r.id!, "entity_group")];
            const a = accounts(r.id!), names = <div key="a">{a.length}<Muted>{a.slice(0, 2).map((m) => m.dba_name).join(", ")}</Muted></div>;
            return view === "site" ? [link, <span key="s">{[r.street, r.city, r.state].filter(Boolean).join(", ") || "—"}</span>, names] : [<div key="n">{link}<Muted>{[r.city, r.state].filter(Boolean).join(", ")}</Muted></div>, ENTITY_TYPES.find((t) => t[0] === r.entity_type)?.[1] ?? "—", parts(r.id!, "site_entity"), names];
          })} />
          <Pager path="/companies" query={{ ...sp, view }} page={page} size={SIZE} total={count ?? 0} />
        </Card>
        {edit && <div className="space-y-6">
          <Card title="New company"><ActionForm action={createEntity} submit="Create company"><Field label="Legal name" name="legal_name" required minLength={2} /><Field label="Type"><Select name="entity_type" empty="Not known yet" options={ENTITY_TYPES} /></Field><Field label="Legal address" name="street" /><div className="grid grid-cols-3 gap-2"><Field label="City" name="city" /><Field label="State" name="state" maxLength={2} /><Field label="ZIP" name="postal_code" /></div><Field label="Website" name="website" /><Check name="separate">This is a separate company with the same name</Check>{s.isPrivateOwner && <Check name="private">Only I can see it</Check>}</ActionForm></Card>
          <Card title="New group"><ActionForm action={createGroup} submit="Create group" variant="secondary"><Field label="Name" name="name" required minLength={2} /><Field label="Notes" name="notes" />{s.isPrivateOwner && <Check name="private">Only I can see it</Check>}</ActionForm></Card>
        </div>}
      </div>
    </>
  );
}
