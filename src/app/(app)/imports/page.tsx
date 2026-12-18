import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, TextLink, table } from "@/components/ui";
import { dateTime, money, periodLabel } from "@/lib/format";
import type { ResidualImport } from "@/lib/types";
import { ImportForm } from "./ImportForm";

export const metadata: Metadata = { title: "Imports" };

export default async function ImportsPage() {
  await requireRole("owner", "staff");
  const supabase = await createClient();
  const { data } = await supabase.from("residual_imports").select("*").order("created_at", { ascending: false }).order("period", { ascending: false }).order("file_name").limit(200);
  const imports = (data ?? []) as ResidualImport[];
  const processors = [...new Set(imports.map((i) => i.processor))].sort();
  const now = new Date();
  const lastMonth = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - 1, 1)).toISOString().slice(0, 7);

  return (
    <>
      <PageHeader title="Residual imports"
        description="Upload a processor residual CSV. Each file is fingerprinted, so the same file can't be imported twice, and each merchant can have only one line of each type per processor per month. A wrong file can be voided by the owner (never deleted), and closed months refuse new imports." />

      <div className="grid gap-6 lg:grid-cols-5">
        <Card title="Import a file" className="lg:col-span-3"><ImportForm processors={processors} defaultPeriod={lastMonth} /></Card>
        <Card title="Accepted format" className="lg:col-span-2">
          <p className="text-sm text-slate-600">One row per merchant. Column names are matched flexibly:</p>
          <ul className="mt-3 space-y-1.5 text-sm text-slate-600">
            <li><b className="text-slate-900">MID</b> <span className="text-slate-400">· required</span> — MID, Merchant ID, Merchant #</li>
            <li><b className="text-slate-900">Residual</b> <span className="text-slate-400">· required</span> — Net Residual, Residual, Amount, Payout</li>
            <li><b className="text-slate-900">DBA</b> — DBA Name, Merchant Name</li>
            <li><b className="text-slate-900">Volume</b> — Volume, Sales Volume, Net Volume</li>
            <li><b className="text-slate-900">Transactions</b> — Transactions, Txn Count</li>
            <li><b className="text-slate-900">Line type</b> — Line Type, Category, Fee Type. Lets one MID have several lines in a month (e.g. residual + monthly fee)</li>
          </ul>
          <p className="mt-3 text-xs text-slate-500">Amounts like <code>$1,234.56</code> and <code>(12.30)</code> are understood. Unknown MIDs are created as unassigned merchants for staff to assign.</p>
        </Card>
      </div>

      <Card title="Import history" className="mt-6" padded={false}>
        {imports.length ? (
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr>
                <th className={table.th}>File</th><th className={table.th}>Processor</th><th className={table.th}>Month</th>
                <th className={table.th}>Result</th><th className={table.thRight}>Amount added</th><th className={table.th}>Imported</th>
              </tr></thead>
              <tbody>
                {imports.map((i) => (
                  <tr key={i.id} className={table.row}>
                    <td className={table.td}><TextLink href={`/imports/${i.id}`}>{i.file_name}</TextLink><div className="font-mono text-[11px] text-slate-400">sha256 {i.file_sha256.slice(0, 12)}…</div></td>
                    <td className={table.td}>{i.processor}</td>
                    <td className={table.td}>{periodLabel(i.period)}</td>
                    <td className={table.td}>
                      <div className="flex flex-wrap gap-1">
                        {i.voided_at && <Badge tone="red">voided</Badge>}
                        <Badge tone="green">{i.inserted_rows} added</Badge>
                        {i.duplicate_rows > 0 && <Badge tone="amber">{i.duplicate_rows} duplicate</Badge>}
                        {i.error_rows > 0 && <Badge tone="red">{i.error_rows} rejected</Badge>}
                        {i.new_merchants > 0 && <Badge tone="blue">{i.new_merchants} new MID</Badge>}
                      </div>
                    </td>
                    <td className={table.tdRight + (i.voided_at ? " text-slate-400 line-through" : "")}>{money(i.inserted_amount)}</td>
                    <td className={table.td}>{dateTime(i.created_at)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : <EmptyState title="No imports yet" />}
      </Card>
    </>
  );
}
