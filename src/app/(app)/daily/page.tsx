import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Select } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, button, input } from "@/components/ui";
import { money, periodLabel } from "@/lib/format";
import { team } from "@/lib/people";
import { thisMonth, today } from "@/lib/time";
import { gapTask } from "./actions";

export const metadata: Metadata = { title: "Daily figures" };
type Row = { processor_id: string; processor: string; expected: number | null; accepted: number; received: number | null; gap: number | null; task_open: boolean };

export default async function Daily({ searchParams }: { searchParams: Promise<{ period?: string }> }) {
  const s = await requireRole("owner");
  const { period: q } = await searchParams, sb = await createClient(), people = await team();
  let period = /^\d{4}-(0[1-9]|1[0-2])$/.test(q ?? "") ? `${q}-01` : "";
  if (!period) { const { data } = await sb.from("residual_imports").select("period").is("voided_at", null).order("period", { ascending: false }).limit(1).maybeSingle(); period = data?.period ?? thisMonth(-1); }
  const { data, error } = await sb.rpc("daily_figures", { p_period: period }); const rows = (data ?? []) as Row[];
  return (
    <>
      <PageHeader title="Daily figures" description="Three different numbers for the same month. They describe the same money at different steps, so they are never added together."
        actions={<form className="flex gap-2"><input type="month" name="period" defaultValue={period.slice(0, 7)} aria-label="Month" className={input} /><button className={button("secondary")}>Show</button></form>} />
      {error && <Alert tone="red">{error.message}</Alert>}
      <Card title={periodLabel(period)} padded={false}><DataTable head={["Processor", ">Expected (first statement)", ">Accepted (published)", ">Received (bank)", ">Gap", "Action"]} empty="No statements for this month" rowKeys={rows.map((r) => r.processor_id)} rows={rows.map((r) => [r.processor, r.expected === null ? "—" : money(r.expected), money(r.accepted), r.received === null ? "Nothing yet" : money(r.received),
        r.gap === null ? "—" : <Badge key="g" tone={Number(r.gap) === 0 ? "green" : "amber"}>{money(r.gap)}</Badge>,
        r.gap !== null && Number(r.gap) !== 0 ? (r.task_open ? <Badge key="t" tone="blue">task open</Badge> : <ActionForm key="f" action={gapTask.bind(null, r.processor_id, r.processor, period, Number(r.gap))} submit="Create task" variant="secondary" inline><Select name="assigned_to" options={people.options} defaultValue={s.userId} ariaLabel="Assign to" className="w-36" /><input type="date" name="due_on" defaultValue={today(1)} aria-label="Due" className={input + " w-36"} /></ActionForm>) : null])} /></Card>
      <p className="mt-3 text-xs text-slate-500">Gap is accepted minus received. The CRM shows the difference; it does not guess the cause.</p>
    </>
  );
}
