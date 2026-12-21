import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, TextLink, button, input } from "@/components/ui";
import { dateTime, money, periodLabel, toPeriod, words } from "@/lib/format";
import { payeeOptions, processorOptions } from "@/lib/people";
import { thisMonth } from "@/lib/time";
import { acceptClose, addItem, loadLegacy, openingBalance, rollback, signOff } from "../actions";

export const metadata: Metadata = { title: "Migration" };
type Inv = { item_id: number; processor: string; period: string; source_file: string | null; source_rows: number | null; source_total: number | null; loaded_rows: number | null; rejected_rows: number | null; crm_total: number | null; difference: number | null; status: string; gap_reason: string | null };
type Cmp = { kind: string; processor: string | null; key: string; legacy: number | null; crm: number | null; difference: number };

export default async function Migration({ params, searchParams }: { params: Promise<{ id: string }>; searchParams: Promise<{ period?: string }> }) {
  const s = await requireRole("owner", "staff"); const { id } = await params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) notFound();
  const sb = await createClient(); const { data: b } = await sb.from("migration_batches").select("*").eq("id", id).maybeSingle(); if (!b) notFound();
  const period = toPeriod((await searchParams).period ?? "") ?? thisMonth(-1);
  const [{ data: inv }, { data: cmp }, { data: closes }, { data: imports }, live, procs, payees] = await Promise.all([sb.rpc("migration_inventory", { p_batch_id: id }), sb.rpc("parallel_compare", { p_batch_id: id, p_period: period }), sb.from("parallel_closes").select("*").eq("batch_id", id).order("period"),
    sb.from("residual_imports").select("id, file_name, processor, period").is("voided_at", null).order("period", { ascending: false }).limit(500), s.isOwner ? sb.rpc("golive_status", { p_batch_id: id }) : null, processorOptions(), payeeOptions()]);
  const items = (inv ?? []) as Inv[], rows = (cmp ?? []) as Cmp[], diffs = rows.filter((r) => Number(r.difference) !== 0), steps = (live?.data ?? []) as { step: string; ok: boolean; detail: string }[], open = b.status === "open", done = closes?.find((c) => c.period === period);
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/migration">Migration</TextLink>} title={b.name} description={b.source} actions={<Badge tone={b.status === "signed_off" ? "green" : open ? "amber" : "gray"}>{words(b.status)}</Badge>} />
      {steps.length > 0 && <Card title="Ready to switch?" className="mb-6"><ul className="space-y-2 text-sm">{steps.map((x) => <li key={x.step} className="flex items-start gap-2"><Badge tone={x.ok ? "green" : "amber"}>{x.ok ? "done" : "not yet"}</Badge><span>{x.step}<Muted>{x.detail}</Muted></span></li>)}</ul>
        {open && <div className="mt-4"><ActionForm action={signOff.bind(null, id)} submit="Sign off the migration" confirm="Sign off? The migration can no longer be changed or rolled back." /></div>}{b.signed_at && <Muted>Signed off {dateTime(b.signed_at)}</Muted>}</Card>}
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          <Card title="History, month by month" padded={false}><DataTable head={["Month", ">Rows (old / loaded)", ">Old total", ">In the CRM", "Status"]} empty="Add the first month" rows={items.map((i) => [<>{i.processor}, {periodLabel(i.period)}<Muted>{i.source_file}</Muted></>, <>{i.source_rows ?? "—"} / {i.loaded_rows ?? "—"}{Number(i.rejected_rows) > 0 && <Muted>{i.rejected_rows} not read</Muted>}</>, i.source_total === null ? "—" : money(i.source_total), i.crm_total === null ? "—" : money(i.crm_total),
            <><Badge tone={i.status === "matched" ? "green" : i.status === "known gap" ? "gray" : "amber"}>{i.status}</Badge>{i.gap_reason && <Muted>{i.gap_reason}</Muted>}{i.status === "check" && <Muted>Differs by {money(i.difference)}</Muted>}</>])} /></Card>
          <Card title={`Side by side · ${periodLabel(period)}`} padded={false} action={<form className="flex gap-2"><input type="month" name="period" defaultValue={period.slice(0, 7)} aria-label="Month" className={input + " py-1"} /><button className={button("secondary", "py-1")}>Show</button></form>}>
            {rows.length > 0 && <div className="px-5 pt-4">{done ? <Alert tone="green" title="Accepted">{done.note} · {dateTime(done.accepted_at)}</Alert> : diffs.length ? <Alert tone="amber" title={`${diffs.length} of ${rows.length} figures differ`}>Find the reason before going on.</Alert> : <Alert tone="green" title={`All ${rows.length} figures agree`}>{s.isOwner && open && <ActionForm action={acceptClose.bind(null, id, period)} submit="Accept this month" inline><input name="note" required minLength={3} placeholder="Note for the record" aria-label="Note" className={input + " w-56"} /></ActionForm>}</Alert>}</div>}
            <DataTable head={["Figure", ">Old system", ">CRM", ">Difference"]} empty="Load the old totals for this month" rows={rows.slice(0, 200).map((r) => [<>{r.kind === "mid" ? "MID" : r.kind === "cash" ? "Bank" : "Partner"} {r.key}<Muted>{r.processor}</Muted></>, r.legacy === null ? "missing" : money(r.legacy), r.crm === null ? "missing" : money(r.crm), <Badge key="d" tone={Number(r.difference) === 0 ? "green" : "amber"}>{money(r.difference)}</Badge>])} />
          </Card>
        </div>
        {open && <div className="space-y-6">
          <Card title="Add or update a month"><ActionForm action={addItem.bind(null, id)} submit="Save"><Field label="Processor"><Select name="processor_id" options={procs} required empty="Choose…" /></Field><Field label="Month" type="month" name="period" required /><Field label="Old file name" name="source_file" /><div className="grid grid-cols-2 gap-2"><Field label="Rows" type="number" min={0} name="source_rows" /><Field label="Total" name="source_total" inputMode="decimal" /></div>
            <Field label="Import that holds it" hint="Import the file on the Imports page first."><Select name="import_id" options={(imports ?? []).map((i) => [i.id as string, `${i.processor} ${periodLabel(i.period)}: ${i.file_name}`] as const)} empty="Not imported yet" /></Field><Field label="If the month is missing, why" name="gap_reason" /></ActionForm></Card>
          <Card title="Load the old totals" description="CSV: kind (mid, partner or cash), processor, key (MID, partner code, or bank reference), amount. Loading again replaces the month."><ActionForm action={loadLegacy.bind(null, id)} submit="Load"><Field label="Month" type="month" name="period" required defaultValue={period.slice(0, 7)} /><Field label="File"><input type="file" name="file" accept=".csv,text/csv" required className="block w-full text-sm" /></Field></ActionForm></Card>
          {s.isOwner && <Card title="Opening balance" description="A loss a partner still has to earn back when the CRM starts."><ActionForm action={openingBalance.bind(null, id)} submit="Record" variant="secondary"><Field label="Partner"><Select name="payee" options={payees.filter(([k]) => !k.startsWith("staff"))} required empty="Choose…" /></Field><Field label="First month in the CRM" type="month" name="before" required /><Field label="Still to recover" name="amount" inputMode="decimal" required /></ActionForm></Card>}
          {s.isOwner && <Card title="Roll back"><ActionForm action={rollback.bind(null, id)} submit="Roll back" variant="danger" confirm="Void every import in this migration? The records stay, marked void."><Field label="Reason" name="reason" required minLength={3} /></ActionForm></Card>}
        </div>}
      </div>
    </>
  );
}
