import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Badge, Card, PageHeader, Stat, input } from "@/components/ui";
import { money, periodLabel } from "@/lib/format";
import { processorOptions } from "@/lib/people";
import { thisMonth, today } from "@/lib/time";
import { addAudit, addRecovery, setAudit } from "./actions";

export const metadata: Metadata = { title: "Schedule audit" };
type Row = { id: string; processor_id: string; item: string; period: string; units: number; billed_rate: number; contract_rate: number; share_pct: number; difference: number; exposure: number; source_ref: string; status: string; note: string | null; audit_recoveries: { amount: number; reference: string }[] };

export default async function ScheduleAudit() {
  await requireRole("owner");
  const [{ data }, procs] = await Promise.all([(await createClient()).from("schedule_audits").select("*, audit_recoveries(amount, reference)").order("period", { ascending: false }).limit(300), processorOptions()]);
  const rows = (data ?? []) as Row[], got = (r: Row) => r.audit_recoveries.reduce((a, x) => a + Number(x.amount), 0), live = rows.filter((r) => r.status !== "dismissed");
  const exposure = live.reduce((a, r) => a + Number(r.exposure), 0), recovered = live.reduce((a, r) => a + got(r), 0);
  return (
    <>
      <PageHeader title="Schedule audit" description="What a processor charged against what the signed schedule says. Exposure is what may be owed to the company; only money received counts as recovered." />
      <div className="grid gap-4 sm:grid-cols-3"><Stat label="Exposure" value={money(exposure)} hint="Not income" /><Stat label="Recovered" value={money(recovered)} /><Stat label="Still open" value={money(exposure - recovered)} /></div>
      <div className="mt-6 grid gap-6 lg:grid-cols-3">
        <Card className="lg:col-span-2" padded={false}><DataTable head={["Item", ">Billed / agreed", ">Difference", ">Our exposure", ">Recovered", "Status"]} empty="Nothing audited yet" rowKeys={rows.map((r) => r.id)} rows={rows.map((r) => [
          <>{r.item}<Muted>{procs.find(([id]) => id === r.processor_id)?.[1]} · {periodLabel(r.period)} · {Number(r.units).toLocaleString("en-US")} units</Muted><Muted>Source: {r.source_ref}</Muted>{r.note && <Muted>{r.note}</Muted>}</>, <>{Number(r.billed_rate)} / {Number(r.contract_rate)}</>, money(r.difference), <>{money(r.exposure)}<Muted>{Number(r.share_pct)}% share</Muted></>, money(got(r)),
          <div key="s" className="space-y-2"><Badge tone={r.status === "settled" ? "green" : r.status === "dismissed" ? "gray" : "amber"}>{r.status}</Badge>
            <details className="text-xs"><summary className="cursor-pointer text-emerald-700">Update</summary><ActionForm action={setAudit.bind(null, r.id)} submit="Save" variant="secondary" inline><Select name="status" options={["open", "disputed", "settled", "dismissed"]} defaultValue={r.status} ariaLabel="Status" /></ActionForm>
              <ActionForm action={addRecovery.bind(null, r.id)} submit="Record money received" variant="secondary" className="mt-3 space-y-2"><input name="amount" inputMode="decimal" required placeholder="Amount" aria-label="Amount" className={input} /><input type="date" name="received_on" required defaultValue={today()} aria-label="Received on" className={input} /><input name="reference" required placeholder="Bank reference" aria-label="Bank reference" className={input} /></ActionForm></details></div>])} /></Card>
        <Card title="Add an item"><ActionForm action={addAudit} submit="Add">
          <Field label="Processor"><Select name="processor_id" options={procs} required empty="Choose…" /></Field><Field label="Fee item" name="item" required /><Field label="Month" type="month" name="period" required defaultValue={thisMonth(-1).slice(0, 7)} /><Field label="Units" hint="Dollars of volume or number of items" name="units" inputMode="decimal" required />
          <div className="grid grid-cols-2 gap-2"><Field label="Billed rate" name="billed_rate" inputMode="decimal" required /><Field label="Agreed rate" name="contract_rate" inputMode="decimal" required /></div><p className="text-xs text-slate-500">For a percentage of volume, enter it as a decimal: 0.20% is 0.002.</p><Field label="Our share %" name="share_pct" inputMode="decimal" defaultValue="100" /><Field label="Where the agreed rate is stated" name="source_ref" required placeholder="Schedule A, page 3" /><Field label="Note" name="note" /></ActionForm></Card>
      </div>
    </>
  );
}
