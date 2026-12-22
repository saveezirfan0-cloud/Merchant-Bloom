import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Badge, Card, EmptyState, PageHeader, button, cx, table } from "@/components/ui";
import { money, periodLabel, toPeriod } from "@/lib/format";
import { DataTable, Field, Muted } from "@/components/fields";
import { closeStatement, saveExpectation, settleGap } from "./actions";

export const metadata: Metadata = { title: "Deposits & statements" };

type Rec = { expected: number; statement: number | null; deposited: number; excludes_private: boolean; statement_gap: number; deposit_gap: number; deposits: { reference: string; amount: number }[] };

export default async function MoneyPage({ searchParams }: { searchParams: Promise<{ period?: string }> }) {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const { data: imps } = await supabase.from("residual_imports").select("processor_id, period").is("voided_at", null).order("period", { ascending: false }).limit(2000);
  const months = [...new Set((imps ?? []).map((i) => i.period))].sort().reverse();
  const period = toPeriod((await searchParams).period ?? "") ?? months[0] ?? new Date().toISOString().slice(0, 7) + "-01";
  const procIds = [...new Set((imps ?? []).filter((i) => i.period === period && i.processor_id).map((i) => i.processor_id as string))];

  const [{ data: procs }, { data: partners }, { data: refs }, { data: closed }] = await Promise.all([
    supabase.from("processors").select("id, name"),
    supabase.from("iso_partners").select("id, name").order("name"),
    supabase.from("referral_partners").select("id, name").order("name"),
    supabase.from("payee_periods").select("*").order("period", { ascending: false }),
  ]);
  const recs = await Promise.all(procIds.map(async (pid) => {
    const { data } = await supabase.rpc("reconciliation", { p_processor_id: pid, p_period: period });
    return { pid, rec: data as Rec | null };
  }));
  const payees = [
    ...(partners ?? []).map((p) => ({ kind: "iso", id: p.id, name: p.name })),
    ...(refs ?? []).map((p) => ({ kind: "referral", id: p.id, name: p.name })),
  ];
  const earnings = await Promise.all(payees.map(async (p) => {
    const { data } = await supabase.rpc("payee_earnings", { p_kind: p.kind, p_payee_id: p.id, p_period: period });
    return Number(data ?? 0);
  }));
  type Check = { processor_id: string; processor: string; expectation_id: string | null; shared_base: number | null; override: number | null; expected: number | null; statement: number | null;
    deposited: number | null; calculation_gap: number | null; cash_gap: number | null; total_gap: number | null; status: string; evidence: string | null; settled_note: string | null };
  const { data: checks } = s.isOwner ? await supabase.rpc("contract_check", { p_period: period }) : { data: null };
  const TONE: Record<string, "green" | "amber" | "gray"> = { matched: "green", settled: "green", gap: "amber" };
  const dash = (v: number | null) => (v === null ? "—" : money(v));
  type Closed = { payee_kind: string; payee_id: string; period: string; earnings: number; true_up: number; true_ups: { period: string; amount: number }[]; carried_in: number; recovered: number; carried_out: number; payable: number };
  const closedRows = (closed ?? []) as Closed[];

  return (
    <>
      <PageHeader title="Deposits & statements" description="E = what the ledger holds, S = the statement's own total, D = what the bank received. Partner statements carry a loss forward and recover it from later earnings (never more than was earned)." />
      <div className="mb-4 flex flex-wrap gap-1.5">
        {months.slice(0, 18).map((m) => (
          <Link key={m} href={`/money?period=${m.slice(0, 7)}`} className={cx("rounded-full px-3 py-1 text-xs font-medium ring-1 ring-inset", m === period ? "bg-slate-900 text-white ring-slate-900" : "bg-white text-slate-600 ring-slate-200")}>{periodLabel(m)}</Link>
        ))}
      </div>
      <Card title={`Reconciliation · ${periodLabel(period)}`} padded={false} action={<Link href="/imports" className={button("secondary")}>Import deposits</Link>}>
        {!recs.length ? <EmptyState title="No statements for this month" /> : (
          <table className={table.table + " w-full"}>
            <thead><tr><th className={table.th}>Processor</th><th className={table.thRight}>Expected (E)</th><th className={table.thRight}>Statement (S)</th><th className={table.thRight}>Deposited (D)</th><th className={table.thRight}>Gap E−D</th><th className={table.th}>Deposits</th></tr></thead>
            <tbody>{recs.map(({ pid, rec }) => rec && (
              <tr key={pid}>
                <td className={table.td}>{(procs ?? []).find((p) => p.id === pid)?.name}</td>
                <td className={table.tdRight}>{money(rec.expected)}</td>
                <td className={table.tdRight}>{money(rec.statement)}{rec.statement_gap !== 0 && <div className="text-xs text-amber-700">S−E {money(rec.statement_gap)}</div>}</td>
                <td className={table.tdRight}>{money(rec.deposited)}</td>
                <td className={table.tdRight}><Badge tone={Number(rec.deposit_gap) === 0 ? "green" : "amber"}>{money(rec.deposit_gap)}</Badge></td>
                <td className={table.td + " text-xs"}>{rec.deposits.map((d) => `${d.reference} ${money(d.amount)}`).join(", ") || "—"}</td>
              </tr>))}
            </tbody>
          </table>
        )}
        {recs.some(({ rec }) => rec?.excludes_private) && <p className="px-5 py-3 text-xs text-slate-500">Private items are not included in E and S. The designated owner sees the full figures.</p>}
      </Card>

      {s.isOwner && (
        <Card title={`Contract check · ${periodLabel(period)}`} className="mt-6" padded={false}
          description="What the contract says we are owed, from a source other than the payer's own statement. Without that source the month stays unverified. An open gap stops payout approval until it is settled.">
          <DataTable head={["Processor", ">Contract", ">Statement", ">Deposit", ">Calculation gap", ">Cash gap", ">Total gap", "Status"]} empty="Nothing to check for this month"
            rowKeys={((checks ?? []) as Check[]).map((c) => c.processor_id)} rows={((checks ?? []) as Check[]).map((c) => [
              <div key="p">{c.processor}{c.evidence && <Muted>{c.evidence}</Muted>}</div>,
              <div key="e">{dash(c.expected)}{c.shared_base !== null && <Muted>of {money(c.shared_base)}</Muted>}{c.override !== null && <Muted>override {money(c.override)}</Muted>}</div>,
              dash(c.statement), dash(c.deposited), dash(c.calculation_gap), dash(c.cash_gap), dash(c.total_gap),
              <div key="s"><Badge tone={TONE[c.status] ?? "gray"}>{c.status}</Badge>{c.settled_note && <Muted>{c.settled_note}</Muted>}
               <div className="mt-2 space-y-2">
                {c.status === "gap" && c.expectation_id && (
                  <ActionForm action={settleGap.bind(null, c.expectation_id)} inline submit="Settle" variant="secondary"><input name="note" required minLength={3} placeholder="How was it settled?" aria-label="How was it settled?" className="w-48 rounded-lg border border-slate-300 px-2 py-1 text-sm" /></ActionForm>)}
                <details><summary className="cursor-pointer text-xs font-medium text-emerald-700">{c.expectation_id ? "Correct the figures" : "Enter contract figures"}</summary>
                  <ActionForm action={saveExpectation.bind(null, c.processor_id, period)} submit="Save" variant="secondary" className="mt-2 w-56">
                    <Field label="Fees collected" name="fees" inputMode="decimal" required />
                    <Field label="Costs before the split" name="costs" inputMode="decimal" />
                    <Field label="Our share %" name="company_pct" inputMode="decimal" required />
                    <Field label="Parent share % (optional)" name="parent_pct" inputMode="decimal" />
                    <Field label="Source of these figures" name="evidence" required minLength={3} />
                  </ActionForm></details>
               </div></div>])} />
        </Card>)}

      <Card title={`Partner statements · ${periodLabel(period)}`} className="mt-6" padded={false}
        description="Earnings include published, unheld lines (split-rule allocations where posted) plus approved adjustments landing in this month. A change to an earlier closed statement is settled in the next one, on its own line.">
        <table className={table.table + " w-full"}>
          <thead><tr><th className={table.th}>Payee</th><th className={table.thRight}>Earnings</th><th className={table.thRight}>Earlier months</th><th className={table.thRight}>Loss brought in</th><th className={table.thRight}>Recovered</th><th className={table.thRight}>Carried forward</th><th className={table.thRight}>Payable</th><th className={table.th}><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>{payees.map((p, i) => {
            const c = closedRows.find((x) => x.payee_kind === p.kind && x.payee_id === p.id && x.period === period);
            const later = closedRows.some((x) => x.payee_kind === p.kind && x.payee_id === p.id && x.period > period);
            return (
              <tr key={`${p.kind}${p.id}`}>
                <td className={table.td}>{p.name} <span className="text-xs text-slate-500">{p.kind === "iso" ? "ISO" : "Referral"}</span></td>
                <td className={table.tdRight}>{money(c ? c.earnings : earnings[i])}</td>
                <td className={table.tdRight}>{c ? money(c.true_up) : "—"}{c?.true_ups.map((t) => <div key={t.period} className="text-xs text-slate-500">{periodLabel(t.period)} {money(t.amount)}</div>)}</td>
                <td className={table.tdRight}>{c ? money(c.carried_in) : "—"}</td>
                <td className={table.tdRight}>{c ? money(c.recovered) : "—"}</td>
                <td className={table.tdRight}>{c ? money(c.carried_out) : "—"}</td>
                <td className={table.tdRight + " font-medium"}>{c ? money(c.payable) : "—"}</td>
                <td className={table.td}>{c ? <Badge tone="green">closed</Badge> : later ? <Badge>later month closed</Badge>
                  : s.isOwner && (earnings[i] !== 0 || closedRows.some((x) => x.payee_kind === p.kind && x.payee_id === p.id)) ? <ActionForm action={closeStatement.bind(null, p.kind, p.id, period)} submit="Close statement" variant="secondary" confirm="Closing is final for this payee and month. Continue?" />
                  : <span className="text-xs text-slate-500">open</span>}</td>
              </tr>);
          })}</tbody>
        </table>
      </Card>
    </>
  );
}
