import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Badge, Card, PageHeader, input } from "@/components/ui";
import { dateOnly, money, words } from "@/lib/format";
import { accountOptions, payeeOptions, processorOptions, programOptions } from "@/lib/people";
import { today } from "@/lib/time";
import { addRate, endRate, importItems } from "./actions";

export const metadata: Metadata = { title: "Per-item payments" };

export default async function Items() {
  const s = await requireRole("owner", "staff");
  const sb = await createClient();
  const [{ data: rates }, { data: events }, { data: pays }, payees, programs, accounts, procs] = await Promise.all([
    sb.from("item_rates").select("*, merchants(dba_name)").order("effective_from", { ascending: false }), sb.from("item_events").select("id, item_ref, mid, status, amount, occurred_on, result, note").order("id", { ascending: false }).limit(100),
    sb.from("item_payouts").select("event_id, amount, payee_kind, payee_id").order("id", { ascending: false }).limit(500), payeeOptions(), programOptions(), accountOptions(), processorOptions()]);
  const who = new Map<string, string>(payees);
  return (
    <>
      <PageHeader title="Per-item payments" description="A fixed amount for each successful item, at the rate approved for that date. The same item is never paid twice, and a full reversal takes the payment back." />
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          <Card title="Items" padded={false}><DataTable head={["Item", "Date", "Status", ">Paid", "Result"]} empty="No items imported" rows={(events ?? []).map((e) => { const p = (pays ?? []).filter((x) => x.event_id === e.id); return [<><span className="font-mono text-xs">{e.item_ref}</span><Muted>{e.mid}</Muted></>, dateOnly(e.occurred_on), words(e.status),
            p.length ? <>{p.map((x, i) => <div key={i}>{money(x.amount)}<Muted>{who.get(`${x.payee_kind}:${x.payee_id}`)}</Muted></div>)}</> : "—", <><Badge tone={e.result === "held" ? "amber" : e.result === "paid" ? "green" : "gray"}>{e.result}</Badge>{e.note && <Muted>{e.note}</Muted>}</>]; })} /></Card>
          <Card title="Approved rates" padded={false}><DataTable head={["Paid to", "For", ">Per item", "Dates", ...(s.isOwner ? [""] : [])]} empty="No rates yet" rowKeys={(rates ?? []).map((r) => r.id)} rows={(rates ?? []).map((r) => [who.get(`${r.payee_kind}:${r.payee_id}`) ?? "—", <>{programs.find((p) => p.id === r.program_id)?.label ?? "—"}<Muted>{r.merchants?.dba_name ?? "Every account"}</Muted></>, `$${Number(r.rate)}`, `${dateOnly(r.effective_from)} – ${r.effective_to ? dateOnly(r.effective_to) : "open"}`,
            ...(s.isOwner ? [r.effective_to ? null : <ActionForm key="e" action={endRate.bind(null, r.id)} submit="End" variant="secondary" inline><input type="date" name="effective_to" required aria-label="Last day" className={input + " w-36"} /></ActionForm>] : [])])} /></Card>
        </div>
        <div className="space-y-6">
          <Card title="Import items" description="CSV with item, mid, status, amount and date."><ActionForm action={importItems} submit="Import"><Field label="Processor"><Select name="processor_id" options={procs} required empty="Choose…" /></Field><Field label="File"><input type="file" name="file" accept=".csv,text/csv" required className="block w-full text-sm" /></Field><Muted>Statuses: success, failed, declined, pending, reversed, partial_refund.</Muted></ActionForm></Card>
          {s.isOwner && <Card title="Approve a rate"><ActionForm action={addRate} submit="Approve rate"><Field label="Paid to"><Select name="payee" options={payees} required empty="Choose…" /></Field><Field label="Program"><Select name="program_id" options={programs.map((p) => [p.id, p.label] as const)} required empty="Choose…" /></Field>
            <Field label="Account"><Select name="merchant_id" options={accounts} empty="Every account in the program" /></Field><Field label="Dollars per item" name="rate" inputMode="decimal" required /><div className="grid grid-cols-2 gap-2"><Field label="From" type="date" name="effective_from" required defaultValue={today()} /><Field label="To" type="date" name="effective_to" /></div></ActionForm></Card>}
        </div>
      </div>
    </>
  );
}
