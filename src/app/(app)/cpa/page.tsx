import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { DataTable } from "@/components/fields";
import { RangeForm } from "@/components/RangeForm";
import { Alert, Card, PageHeader, Stat, button } from "@/components/ui";
import { dateOnly, money, words } from "@/lib/format";
import { monthRange } from "@/lib/range";

export const metadata: Metadata = { title: "Accounting export" };
type Row = { entry_type: string; entry_date: string | null; reference: string; party: string; description: string; amount: number };

export default async function Cpa({ searchParams }: { searchParams: Promise<{ from?: string; to?: string }> }) {
  await requireRole("owner", "cpa");
  const r = monthRange(await searchParams), sb = await createClient();
  const [{ data, error }, { data: sum }, { data: paid }] = await Promise.all([sb.rpc("cpa_export", { p_from: r.from, p_to: r.to }), sb.rpc("cpa_summary", { p_from: r.from, p_to: r.to }), sb.rpc("cpa_payees", { p_from: r.from, p_to: r.to })]);
  const payees = (paid ?? []) as { payee_kind: string; payee_id: string; payee: string; year: number; payments: number; paid: number; simulated: number }[];
  const s = sum as { received: number; paid: number; expenses: number; undated: number } | null, rows = (data ?? []) as Row[];
  return (
    <>
      <PageHeader title="Accounting export" description="Money received, payments made and costs for the chosen months. No merchant files, documents or bank details." actions={<><RangeForm from={r.fromM} to={r.toM} /><a href={`/api/export/cpa?from=${r.fromM}&to=${r.toM}`} className={button("primary")}>Download CSV</a></>} />
      {error && <Alert tone="red">{error.message}</Alert>}
      <div className="grid gap-4 sm:grid-cols-3"><Stat label="Received" value={money(s?.received)} /><Stat label="Paid to partners" value={money(s?.paid)} /><Stat label="Costs" value={money(s?.expenses)} /></div>
      {Number(s?.undated ?? 0) !== 0 && <div className="mt-4"><Alert tone="amber" title={`${money(s?.undated)} of deposits have no date`}>They are listed below with no date and are not in Received, because the year they belong to is not known.</Alert></div>}
      <Card className="mt-6" padded={false} title="Paid to each partner" description="Confirmed payments by the calendar year they were paid in, all programs together."><DataTable head={["Partner", "Year", ">Payments", ">Paid"]} empty="No confirmed payments in this range" rowKeys={payees.map((x) => `${x.payee_id}:${x.year}`)} rows={payees.map((x) => [x.payee, x.year, x.payments, <>{money(x.paid)}{Number(x.simulated) > 0 && <div className="text-xs text-slate-500">{Number(x.simulated) === Number(x.paid) ? "simulated" : `${money(x.simulated)} simulated`}</div>}</>])} /></Card>
      <Card className="mt-6" padded={false}><DataTable head={["Date", "Type", "Party", "Reference", ">Amount"]} empty="No entries in this range" rows={rows.slice(0, 500).map((x) => [dateOnly(x.entry_date), words(x.entry_type), <>{x.party}<div className="text-xs text-slate-500">{x.description}</div></>, x.reference, money(x.amount)])} />
        {rows.length > 500 && <p className="px-5 py-3 text-xs text-slate-500">Showing 500 of {rows.length}. The download has all of them.</p>}</Card>
    </>
  );
}
