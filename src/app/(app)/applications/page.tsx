import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Pager, pageOf } from "@/components/Pager";
import { Badge, Card, PageHeader, TextLink, button, cx, input } from "@/components/ui";
import { dateOnly, words } from "@/lib/format";
import { can, like, options } from "@/lib/links";
import { BUCKETS, PRODUCTS, bucketLabel, bucketTone } from "@/lib/lists";
import { partnerOptions, programOptions, team } from "@/lib/people";
import { startApplication } from "./actions";

export const metadata: Metadata = { title: "Applications" };
const SIZE = 50, SORT = { newest: ["status_on", false], oldest: ["status_on", true], due: ["next_action_due", true], name: ["dba_name", true] } as const;
type SP = { q?: string; stage?: string; program?: string; iso?: string; person?: string; processor?: string; from?: string; to?: string; sort?: keyof typeof SORT; view?: string; page?: string; lead?: string; entity?: string };
type Row = { id: string; ref: string; dba_name: string; legal_name: string; site_name: string | null; state: string | null; product: string; bucket: string; status: string; status_on: string; program_id: string; assigned_to: string | null; next_action: string | null; next_action_due: string | null; mid: string | null; version: number; approved_version: number | null };

export default async function Applications({ searchParams }: { searchParams: Promise<SP> }) {
  const s = await requireRole("owner", "staff"), sp = await searchParams, page = pageOf(sp.page), sb = await createClient(), board = sp.view === "board", [col, asc] = SORT[sp.sort ?? "newest"] ?? SORT.newest;
  let q = sb.from("application_list").select("*", { count: "exact" }).order(col, { ascending: asc, nullsFirst: false }).order("id").range(board ? 0 : (page - 1) * SIZE, board ? 499 : page * SIZE - 1);
  if (sp.q) { const l = like(sp.q); q = q.or(`dba_name.ilike.${l},legal_name.ilike.${l},ref.ilike.${l},mid.ilike.${l},site_name.ilike.${l}`); }
  if (sp.stage) q = q.eq("bucket", sp.stage);
  if (sp.program) q = q.eq("program_id", sp.program);
  if (sp.processor) q = q.in("program_id", (await programOptions()).filter((p) => p.processor_id === sp.processor).map((p) => p.id));
  if (sp.iso) q = q.eq("iso_partner_id", sp.iso);
  if (sp.person) q = q.eq("assigned_to", sp.person);
  if (sp.from) q = q.gte("status_on", sp.from);
  if (sp.to) q = q.lte("status_on", sp.to);
  const [{ data, count }, { data: counts }, programs, partners, people, [edit], entities, { data: sites }, leads] = await Promise.all([q, sb.rpc("pipeline_counts", { p_from: sp.from || null, p_to: sp.to || null, p_program: sp.program || null, p_iso: sp.iso || null, p_assigned: sp.person || null }),
    programOptions(), partnerOptions(), team(), can("applications", "edit"), options("legal_entity"), sb.from("sites").select("id, name, street, city").is("merged_into", null).is("archived_at", null).order("name").limit(1000), options("lead")]);
  const rows = (data ?? []) as Row[], prog = (id: string) => programs.find((p) => p.id === id)?.label ?? "—", n = new Map(((counts ?? []) as { bucket: string; applications: number; locations: number; entities: number }[]).map((c) => [c.bucket, c]));
  const url = (over: Partial<SP>) => `/applications?${new URLSearchParams(Object.entries({ ...sp, page: undefined, ...over }).filter((e): e is [string, string] => Boolean(e[1])))}`;
  return (
    <>
      <PageHeader title="Applications" description="Each application is one location, one program and one product. An approval is not a live account: live needs a verified transaction or settlement."
        actions={<><Link href={url({ view: board ? undefined : "board" })} className={button("secondary")}>{board ? "List" : "Board"}</Link>{edit && <Link href="/merchants/register" className={button("secondary")}>Register an issued MID</Link>}<Link href="/applications/setup" className={button("ghost")}>Forms and rules</Link></>} />
      <div className="mb-6 grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-6">{BUCKETS.map(([b, l]) => { const c = n.get(b); return (
        <Link key={b} href={url({ stage: sp.stage === b ? undefined : b })} aria-current={sp.stage === b ? "true" : undefined} className={cx("rounded-xl border bg-white p-3 shadow-sm hover:border-emerald-400", sp.stage === b ? "border-emerald-500 ring-1 ring-emerald-500" : "border-slate-200")}><div className="text-xs text-slate-500">{l}</div><div className="mt-1 text-xl font-semibold tabular-nums">{c?.applications ?? 0}</div><div className="text-[11px] text-slate-500">{c ? `${c.locations} location${Number(c.locations) === 1 ? "" : "s"}, ${c.entities} compan${Number(c.entities) === 1 ? "y" : "ies"}` : "none"}</div></Link>); })}</div>
      <Card padded={false} title={<form className="flex flex-wrap items-end gap-2">{sp.view && <input type="hidden" name="view" value={sp.view} />}
        <input name="q" defaultValue={sp.q} placeholder="Name, reference or MID" aria-label="Search applications" className={input + " w-52"} /><Select name="stage" ariaLabel="Stage" empty="Every stage" options={BUCKETS} defaultValue={sp.stage} className="w-48" /><Select name="program" ariaLabel="Program" empty="Every program" options={programs.map((p) => [p.id, p.label] as const)} defaultValue={sp.program} className="w-52" />
        <Select name="iso" ariaLabel="ISO" empty="Every ISO" options={partners.iso} defaultValue={sp.iso} className="w-40" /><Select name="person" ariaLabel="Assigned to" empty="Anyone" options={people.options} defaultValue={sp.person} className="w-40" />
        <input type="date" name="from" aria-label="Stage date from" defaultValue={sp.from} className={input + " w-38"} /><input type="date" name="to" aria-label="Stage date to" defaultValue={sp.to} className={input + " w-38"} /><Select name="sort" ariaLabel="Order" options={[["newest", "Newest first"], ["oldest", "Longest in stage"], ["due", "Next action due"], ["name", "Name"]]} defaultValue={sp.sort ?? "newest"} className="w-40" />
        <button className={button("secondary")}>Apply</button><TextLink href={board ? "/applications?view=board" : "/applications"} className="px-2 py-2 text-sm">Clear</TextLink></form>}>
        {board ? <div className="flex gap-4 overflow-x-auto p-4">{BUCKETS.filter(([b]) => !sp.stage || sp.stage === b).map(([b, l]) => { const c = rows.filter((r) => r.bucket === b); return c.length ? <section key={b} aria-label={l} className="w-64 shrink-0"><h3 className="mb-2 text-xs font-semibold text-slate-600">{l} ({c.length})</h3><div className="space-y-2">{c.map((r) => <div key={r.id} className="rounded-lg border border-slate-200 bg-white p-3 text-sm shadow-sm"><TextLink href={`/applications/${r.id}`}>{r.dba_name}</TextLink><Muted>{r.ref} · {prog(r.program_id)}</Muted><Muted>{people.name(r.assigned_to)} · since {dateOnly(r.status_on)}</Muted>{r.next_action && <Muted>{r.next_action}{r.next_action_due ? `, ${dateOnly(r.next_action_due)}` : ""}</Muted>}</div>)}</div></section> : null; })}</div>
          : <><DataTable head={["Application", "Program", "Stage", "Assigned to", "Next action"]} empty="No application matches" rows={rows.map((r) => [
            <div key="a"><TextLink href={`/applications/${r.id}`}>{r.dba_name}</TextLink><Muted>{r.ref} · {r.legal_name}{r.site_name ? ` · ${r.site_name}${r.state ? `, ${r.state}` : ""}` : ""}</Muted></div>, <div key="p">{prog(r.program_id)}<Muted>{words(r.product)}{r.mid ? ` · MID ${r.mid}` : ""}</Muted></div>,
            <div key="s"><Badge tone={bucketTone(r.bucket)}>{bucketLabel(r.bucket)}</Badge><Muted>{words(r.status)} since {dateOnly(r.status_on)}</Muted></div>, r.assigned_to ? people.name(r.assigned_to) : <Badge key="n" tone="amber">no one</Badge>, <div key="n">{r.next_action ?? "—"}<Muted>{r.next_action_due ? dateOnly(r.next_action_due) : ""}</Muted></div>])} />
          <Pager path="/applications" query={sp as Record<string, string>} page={page} size={SIZE} total={count ?? 0} /></>}
      </Card>
      {edit && <Card title="Start an application" className="mt-6" description="Company and location details are copied in from the record. Repeating the same location, program and product is refused."><ActionForm action={startApplication} submit="Start">
        <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4"><Field label="Company"><Select name="legal_entity_id" required empty="Choose…" options={entities} defaultValue={sp.entity} /></Field><Field label="Location"><Select name="site_id" empty="Choose later" options={(sites ?? []).map((x) => [x.id, [x.name, x.street, x.city].filter(Boolean).join(", ")] as const)} /></Field><Field label="Trading name (DBA)" name="dba_name" required minLength={2} /><Field label="Program"><Select name="program_id" required empty="Choose…" options={programs.map((p) => [p.id, p.label] as const)} /></Field>
          <Field label="Product"><Select name="product" options={PRODUCTS} defaultValue="card" /></Field><Field label="From lead"><Select name="lead_id" empty="None" options={leads} defaultValue={sp.lead} /></Field><Field label="ISO"><Select name="iso_partner_id" empty="None" options={partners.iso} /></Field><Field label="Assigned to"><Select name="assigned_to" empty="No one yet" options={people.options} defaultValue={s.userId} /></Field>
          {s.isOwner && <Field label="Why a second one is allowed" name="duplicate_reason" hint="Only when one already exists" />}</div></ActionForm></Card>}
    </>
  );
}
