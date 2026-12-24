import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Badge, Card, EmptyState, PageHeader, TextLink, input, label, table } from "@/components/ui";
import { DataTable } from "@/components/fields";
import { dateOnly, money, periodLabel } from "@/lib/format";
import { today } from "@/lib/time";
import { allocate, calculate, createSchedule, poolShares, referenceSplit } from "./actions";

export const metadata: Metadata = { title: "Pricing" };

const MODE_LABEL: Record<string, string> = {
  marginal: "Tiered (each band at its own rate)", all_volume: "Tiered (all volume at the reached rate)",
  flat: "Flat rate", pct_fixed: "% + fixed per transaction", unconfirmed: "Tier method not confirmed (on hold)",
};
type Band = { upto: number | null; rate: number };

export default async function PricingPage({ searchParams }: { searchParams: Promise<{ year?: string }> }) {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data: schedules }, { data: procs }, { data: programs }] = await Promise.all([
    supabase.from("pricing_schedules_view").select("*").order("created_at", { ascending: false }),
    supabase.from("processors").select("id, name").order("name"),
    supabase.from("programs").select("id, name, processor_id").order("name"),
  ]);
  // Pooled volume of one calendar year with its running total, owner only.
  const asked = Number((await searchParams).year), thisYear = Number(today().slice(0, 4)), year = asked >= 2000 && asked <= thisYear ? asked : thisYear;
  const { data: pooled } = s.isOwner ? await supabase.rpc("pooled_costs", { p_from: `${year}-01-01`, p_to: `${year}-12-31` }) : { data: null };
  type Pool = { schedule_id: string; schedule: string; period: string; units: number; merchants: number; cost: number | null; savings: number | null; note: string | null };
  const pools = (pooled ?? []) as Pool[];
  const totals = [...new Set(pools.map((p) => p.schedule_id))].map((id) => { const l = pools.filter((p) => p.schedule_id === id); return { name: l[0].schedule, units: l.reduce((a, p) => a + Number(p.units), 0), cost: l.reduce((a, p) => a + Number(p.cost ?? 0), 0), held: l.some((p) => p.cost === null) }; });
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
            {sc.mode === "unconfirmed" && <p className="mb-3 text-sm text-amber-700">No cost is worked out until the agreement confirms how the tiers apply.</p>}
            {sc.mode !== "unconfirmed" && <ActionForm action={calculate.bind(null, sc.id)} inline submit="Calculate" variant="secondary" resetOnOk={false}>
              {sc.mode === "pct_fixed"
                ? <div><label className="block"><span className={label}>Transaction amounts</span><input name="txns" placeholder="1, 50, 100" className={input + " w-56"} /></label></div>
                : <div><label className="block"><span className={label}>Units</span><input name="units" type="number" step="any" defaultValue={2400} className={input + " w-32"} /></label></div>}
            </ActionForm>}
            {s.isOwner && sc.reference_rate !== null && sc.mode !== "unconfirmed" && sc.mode !== "pct_fixed" && (
              <details className="mt-3"><summary className="cursor-pointer text-sm font-medium text-emerald-700">Partner share on the reference cost</summary>
                <ActionForm action={referenceSplit.bind(null, sc.id)} inline submit="Work out" variant="secondary" resetOnOk={false} className="mt-3">
                  <div><label className="block"><span className={label}>Items</span><input name="units" defaultValue="2400" inputMode="decimal" className={input + " w-24"} /></label></div>
                  <div><label className="block"><span className={label}>Fees collected</span><input name="fees" defaultValue="5000" inputMode="decimal" className={input + " w-28"} /></label></div>
                  <div><label className="block"><span className={label}>Partner %</span><input name="pct" defaultValue="20" inputMode="decimal" className={input + " w-20"} /></label></div>
                </ActionForm>
              </details>)}
          </Card>
        ))}
      </div>

      {s.isOwner && (
        <Card title={`Pooled volume ${year}`} className="mt-6" padded={false} action={<span className="flex gap-3 text-sm"><TextLink href={`/pricing?year=${year - 1}`}>{year - 1}</TextLink>{year < thisYear && <TextLink href={`/pricing?year=${year + 1}`}>{year + 1}</TextLink>}</span>} description="Every account in the same processor program counts together, and the bands start again each month. A schedule needs a processor to appear here.">
          <DataTable head={["Month", "Schedule", ">Accounts", ">Items", ">Cost", ">Saving", "Share by account"]} empty={`No pooled volume in ${year}`}
            rowKeys={pools.map((p) => `${p.schedule_id}${p.period}`)} rows={pools.map((p) => [periodLabel(p.period), p.schedule, p.merchants, p.units, p.cost === null ? "—" : money(p.cost), p.savings === null ? "—" : money(p.savings),
              p.note ?? <ActionForm key="s" action={poolShares.bind(null, p.schedule_id, p.period)} inline submit="Show" variant="ghost" resetOnOk={false}><span /></ActionForm>])} />
          {totals.map((t) => <p key={t.name} className="border-t border-slate-100 px-4 py-2 text-sm" data-ytd>{t.name}, year to date: <b>{t.units.toLocaleString("en-US")} items</b>, cost <b>{money(t.cost)}</b>{t.held && " (without the months on hold)"}</p>)}
        </Card>)}

      <div className="mt-6 grid gap-4 lg:grid-cols-2">
        <Card title="Split a total by weights" description="Leftover cents go to the largest remainders, so the parts always add up.">
          <ActionForm action={allocate} inline submit="Split" variant="secondary" resetOnOk={false}>
            <div><label className="block"><span className={label}>Total</span><input name="total" type="number" step="0.01" defaultValue={2700} className={input + " w-28"} /></label></div>
            <div><label className="block"><span className={label}>Weights</span><input name="weights" defaultValue="900, 800, 700" className={input + " w-44"} /></label></div>
          </ActionForm>
        </Card>
        {s.isOwner && (
          <Card title="New schedule">
            <ActionForm action={createSchedule} submit="Save schedule">
              <div className="grid gap-3 sm:grid-cols-2">
                <div><label className="block"><span className={label}>Name</span><input name="name" required className={input} /></label></div>
                <div><label className="block"><span className={label}>Type</span><select name="mode" className={input}>{Object.entries(MODE_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label></div>
                <div><label className="block"><span className={label}>Processor</span><select name="processor_id" className={input}><option value="">Any</option>{(procs ?? []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label></div>
                <div><label className="block"><span className={label}>Program</span><select name="program_id" className={input}><option value="">Any</option>{(programs ?? []).map((p) => <option key={p.id} value={p.id}>{procName(p.processor_id)} · {p.name}</option>)}</select></label></div>
                <div className="sm:col-span-2"><label className="block"><span className={label}>Bands (tiered types) — one per line: up to, rate</span><textarea name="bands" rows={3} defaultValue={"1000, 1.20\n2000, 1.10\nrest, 1.00"} className={input + " font-mono"} /></label></div>
                <div><label className="block"><span className={label}>Flat rate</span><input name="flat_rate" type="number" step="any" className={input} /></label></div>
                <div><label className="block"><span className={label}>% per transaction</span><input name="pct" type="number" step="any" className={input} /></label></div>
                <div><label className="block"><span className={label}>Fixed fee</span><input name="fixed_fee" type="number" step="any" className={input} /></label></div>
                <div><label className="block"><span className={label}>Minimum fee</span><input name="min_fee" type="number" step="any" className={input} /></label></div>
                <div><label className="block"><span className={label}>Reference rate (owner only)</span><input name="reference_rate" type="number" step="any" className={input} /></label></div>
              </div>
            </ActionForm>
          </Card>
        )}
      </div>
    </>
  );
}
