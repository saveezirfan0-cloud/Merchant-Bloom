import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Badge, Card, EmptyState, PageHeader, input, label, table } from "@/components/ui";
import { dateOnly, money } from "@/lib/format";
import { allocate, calculate, createSchedule } from "./actions";

export const metadata: Metadata = { title: "Pricing" };

const MODE_LABEL: Record<string, string> = {
  marginal: "Tiered (each band at its own rate)", all_volume: "Tiered (all volume at the reached rate)",
  flat: "Flat rate", pct_fixed: "% + fixed per transaction",
};
type Band = { upto: number | null; rate: number };

export default async function PricingPage() {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data: schedules }, { data: procs }, { data: programs }] = await Promise.all([
    supabase.from("pricing_schedules_view").select("*").order("created_at", { ascending: false }),
    supabase.from("processors").select("id, name").order("name"),
    supabase.from("programs").select("id, name, processor_id").order("name"),
  ]);
  const procName = (id: string | null) => (procs ?? []).find((p) => p.id === id)?.name ?? "Any processor";

  return (
    <>
      <PageHeader title="Pricing" description="Volume pricing schedules and a calculator. Rounding is to the cent, and a split by weights always adds back to the total." />
      <div className="grid gap-4 lg:grid-cols-2">
        {!schedules?.length && <Card title="No schedules"><EmptyState title="No pricing schedules yet" /></Card>}
        {(schedules ?? []).map((sc) => (
          <Card key={sc.id} title={<span className="flex items-center gap-2">{sc.name}<Badge>{MODE_LABEL[sc.mode] ?? sc.mode}</Badge></span>}
            description={`${procName(sc.processor_id)} · from ${dateOnly(sc.effective_from)}${sc.effective_to ? ` to ${dateOnly(sc.effective_to)}` : ""}`}>
            {(sc.mode === "marginal" || sc.mode === "all_volume") && (
              <table className={table.table + " mb-3 w-full"}><thead><tr><th className={table.th}>Up to</th><th className={table.thRight}>Rate</th></tr></thead>
                <tbody>{(sc.bands as Band[]).map((b, i) => <tr key={i}><td className={table.td}>{b.upto ?? "and above"}</td><td className={table.tdRight}>{money(b.rate)}</td></tr>)}</tbody></table>)}
            {sc.mode === "flat" && <p className="mb-3 text-sm">Rate {money(sc.flat_rate)} per unit</p>}
            {sc.mode === "pct_fixed" && <p className="mb-3 text-sm">{sc.pct}% + {money(sc.fixed_fee)} per transaction, minimum {money(sc.min_fee)}</p>}
            {s.isOwner && sc.reference_rate !== null && <p className="mb-3 text-xs text-slate-500">Reference rate (owner only): {money(sc.reference_rate)}</p>}
            <ActionForm action={calculate.bind(null, sc.id)} inline submit="Calculate" variant="secondary" resetOnOk={false}>
              {sc.mode === "pct_fixed"
                ? <div><label className={label}>Transaction amounts</label><input name="txns" placeholder="1, 50, 100" className={input + " w-56"} /></div>
                : <div><label className={label}>Units</label><input name="units" type="number" step="any" defaultValue={2400} className={input + " w-32"} /></div>}
            </ActionForm>
          </Card>
        ))}
      </div>

      <div className="mt-6 grid gap-4 lg:grid-cols-2">
        <Card title="Split a total by weights" description="Leftover cents go to the largest remainders, so the parts always add up.">
          <ActionForm action={allocate} inline submit="Split" variant="secondary" resetOnOk={false}>
            <div><label className={label}>Total</label><input name="total" type="number" step="0.01" defaultValue={2700} className={input + " w-28"} /></div>
            <div><label className={label}>Weights</label><input name="weights" defaultValue="900, 800, 700" className={input + " w-44"} /></div>
          </ActionForm>
        </Card>
        {s.isOwner && (
          <Card title="New schedule">
            <ActionForm action={createSchedule} submit="Save schedule">
              <div className="grid gap-3 sm:grid-cols-2">
                <div><label className={label}>Name</label><input name="name" required className={input} /></div>
                <div><label className={label}>Type</label><select name="mode" className={input}>{Object.entries(MODE_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></div>
                <div><label className={label}>Processor</label><select name="processor_id" className={input}><option value="">Any</option>{(procs ?? []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></div>
                <div><label className={label}>Program</label><select name="program_id" className={input}><option value="">Any</option>{(programs ?? []).map((p) => <option key={p.id} value={p.id}>{procName(p.processor_id)} · {p.name}</option>)}</select></div>
                <div className="sm:col-span-2"><label className={label}>Bands (tiered types) — one per line: up to, rate</label><textarea name="bands" rows={3} defaultValue={"1000, 1.20\n2000, 1.10\nrest, 1.00"} className={input + " font-mono"} /></div>
                <div><label className={label}>Flat rate</label><input name="flat_rate" type="number" step="any" className={input} /></div>
                <div><label className={label}>% per transaction</label><input name="pct" type="number" step="any" className={input} /></div>
                <div><label className={label}>Fixed fee</label><input name="fixed_fee" type="number" step="any" className={input} /></div>
                <div><label className={label}>Minimum fee</label><input name="min_fee" type="number" step="any" className={input} /></div>
                <div><label className={label}>Reference rate (owner only)</label><input name="reference_rate" type="number" step="any" className={input} /></div>
              </div>
            </ActionForm>
          </Card>
        )}
      </div>
    </>
  );
}
