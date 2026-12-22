import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { RangeForm } from "@/components/RangeForm";
import { Alert, Badge, Card, PageHeader, Stat, input } from "@/components/ui";
import { dateOnly, money, periodLabel, words } from "@/lib/format";
import { accountOptions } from "@/lib/people";
import { monthRange } from "@/lib/range";
import { addExpense, voidExpense } from "./actions";

export const metadata: Metadata = { title: "Owner profit" };
type Row = { month: string; gross: number; partner_shares: number; retained: number; salaries: number; commissions: number; overhead: number; service: number; net: number };
type Day = { day: string; received: number; paid_out: number; expenses: number; net: number };

export default async function Profit({ searchParams }: { searchParams: Promise<{ from?: string; to?: string }> }) {
  await requireRole("owner");
  const r = monthRange(await searchParams), sb = await createClient();
  const [{ data, error }, { data: days }, { data: exp }, accounts] = await Promise.all([
    sb.rpc("owner_profit", { p_from: r.from, p_to: r.to }), sb.rpc("owner_cash_days", { p_from: r.from, p_to: r.to }),
    sb.from("business_expenses").select("id, kind, incurred_on, amount, description, voided_at, void_reason, merchants(dba_name)").gte("incurred_on", r.from).lte("incurred_on", r.to).order("incurred_on", { ascending: false }).limit(300), accountOptions()]);
  const rows = (data ?? []) as Row[]; const sum = (k: keyof Row) => rows.reduce((a, x) => a + Number(x[k]), 0);
  const cols: (keyof Row)[] = ["gross", "partner_shares", "retained", "salaries", "commissions", "overhead", "service", "net"];
  return (
    <>
      <PageHeader title="Owner profit" description="What the company keeps after partner shares, salaries, commissions and costs. Residuals count in the month they belong to; the cash table shows the days money moved." actions={<RangeForm from={r.fromM} to={r.toM} />} />
      {error && <Alert tone="red">{error.message}</Alert>}
      <div className="grid grid-cols-2 gap-4 lg:grid-cols-4"><Stat label="Residuals" value={money(sum("gross"))} hint="Before partner shares" /><Stat label="Retained" value={money(sum("retained"))} hint={`${money(sum("partner_shares"))} to partners`} />
        <Stat label="Costs" value={money(sum("salaries") + sum("commissions") + sum("overhead") + sum("service"))} hint="Salaries, commissions, overhead, service" /><Stat accent label="Owner net" value={money(sum("net"))} hint={`${rows.length} month(s)`} /></div>
      <Card className="mt-6" title="By month" padded={false}><DataTable head={["Month", ">Residuals", ">Partner shares", ">Retained", ">Salaries", ">Commissions", ">Overhead", ">Service", ">Owner net"]} empty="No figures in this range"
        rows={rows.map((x) => [periodLabel(x.month), ...cols.map((c) => c === "net" ? <b key={c}>{money(x[c])}</b> : money(x[c]))])} foot={rows.length ? ["Total", ...cols.map((c) => money(sum(c)))] : undefined} /></Card>
      <div className="mt-6 grid gap-6 lg:grid-cols-3">
        <Card className="lg:col-span-2" title="Costs" padded={false}><DataTable head={["Date", "Cost", ">Amount", ""]} empty="No costs recorded" rowKeys={(exp ?? []).map((e) => e.id)} rows={(exp ?? []).map((e) => [dateOnly(e.incurred_on),
          <><span className={e.voided_at ? "line-through text-slate-500" : ""}>{e.description}</span><Muted>{words(e.kind)}{(e.merchants as unknown as { dba_name: string } | null)?.dba_name && ` · ${(e.merchants as unknown as { dba_name: string }).dba_name}`}</Muted></>, money(e.amount),
          e.voided_at ? <><Badge>void</Badge><Muted>{e.void_reason}</Muted></> : <details key="v" className="text-xs"><summary className="cursor-pointer text-slate-500">Void</summary><ActionForm action={voidExpense.bind(null, e.id)} submit="Void" variant="secondary" inline><input name="reason" required aria-label="Reason" placeholder="Reason" className={input + " w-36"} /></ActionForm></details>])} /></Card>
        <Card title="Record a cost"><ActionForm action={addExpense} submit="Record">
          <Field label="Kind"><Select name="kind" options={[["salary", "Salary"], ["commission", "Commission paid outside the CRM"], ["overhead", "Overhead"], ["service", "Service to an account"]]} /></Field><Field label="Date" type="date" name="incurred_on" defaultValue={r.today} required />
          <Field label="Amount" name="amount" inputMode="decimal" required /><Field label="Description" name="description" required /><Field label="Account" hint="Needed for service costs. It feeds Location results."><Select name="merchant_id" options={accounts} empty="None" /></Field></ActionForm></Card>
      </div>
      <Card className="mt-6" title="Cash by day" description="Deposits received, partner payments confirmed, and costs." padded={false}><DataTable head={["Day", ">Received", ">Paid out", ">Costs", ">Net"]} empty="No money moved in this range" rows={((days ?? []) as Day[]).map((d) => [dateOnly(d.day), money(d.received), money(d.paid_out), money(d.expenses), money(d.net)])} /></Card>
    </>
  );
}
