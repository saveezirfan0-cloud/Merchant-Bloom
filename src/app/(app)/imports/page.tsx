import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, TextLink, table } from "@/components/ui";
import { dateTime, money, periodLabel } from "@/lib/format";
import type { ResidualImport } from "@/lib/types";
import { programOptions } from "@/lib/people";
import { ImportForm } from "./ImportForm";
import { ActionForm } from "@/components/ActionForm";
import { Field } from "@/components/fields";
import { importAccounts, importDeposits } from "./actions";

export const metadata: Metadata = { title: "Imports" };

export default async function ImportsPage() {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data }, { data: procs }, programs] = await Promise.all([
    supabase.from("residual_imports").select("*").order("created_at", { ascending: false }).order("period", { ascending: false }).order("file_name").limit(200),
    supabase.from("processors").select("name").order("name"),
    programOptions(),
  ]);
  const imports = (data ?? []) as (ResidualImport & { held_rows: number; revision_rows: number; control_total: number | null; layout_version: number | null })[];
  const processors = (procs ?? []).map((p) => p.name);
  const now = new Date();
  const lastMonth = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - 1, 1)).toISOString().slice(0, 7);

  return (
    <>
      <PageHeader title="Residual imports"
        description="Upload a processor statement. The original file, its column layout version, row count and control total are kept. Lines with the processor's own line ID are matched by that ID; a changed amount is staged for owner approval, never overwritten. Unknown accounts, missing assignments and zero splits are held in the exception queue." />

      <div className="grid gap-6 lg:grid-cols-5">
        <Card title="Import a file" className="lg:col-span-3"><ImportForm processors={processors} programs={programs} defaultPeriod={lastMonth} /></Card>
        <Card title="Accepted format" className="lg:col-span-2">
          <p className="text-sm text-slate-600">One row per merchant. Column names are matched flexibly:</p>
          <ul className="mt-3 space-y-1.5 text-sm text-slate-600">
            <li><b className="text-slate-900">MID</b> <span className="text-slate-400">· required</span> — MID, Merchant ID, Merchant #</li>
            <li><b className="text-slate-900">Residual</b> <span className="text-slate-400">· required</span> — Net Residual, Residual, Amount, Payout</li>
            <li><b className="text-slate-900">DBA</b> — DBA Name, Merchant Name</li>
            <li><b className="text-slate-900">Volume</b> — Volume, Sales Volume, Net Volume</li>
            <li><b className="text-slate-900">Transactions</b> — Transactions, Txn Count</li>
            <li><b className="text-slate-900">Line ID</b> — Line ID, Reference, Line Ref. Strongly recommended: two lines with the same amount stay two lines</li>
            <li><b className="text-slate-900">Line type</b> — Line Type, Category, Fee Type</li>
          </ul>
          <p className="mt-3 text-xs text-slate-500">Amounts like <code>$1,234.56</code>, <code>(12.30)</code> or a <code>net_cents</code> column are understood. Without line IDs, rows are reconciled by grouped counts: identical rows are both kept, and a changed amount next to a missing row is held for an explicit replace / add / reject decision.</p>
        </Card>
      </div>

      <div className="mt-6 grid gap-6 lg:grid-cols-2">
        {s.isOwner && (
          <Card title="Account file" description="processor, mid, location, partner, split_pct, house_approved — MIDs are kept as text (001 stays 001).">
            <ActionForm action={importAccounts} submit="Import accounts">
              <input name="file" type="file" accept=".csv,text/csv" required className="block w-full text-sm" />
            </ActionForm>
          </Card>
        )}
        <Card title="Bank deposit file" description="processor, month, reference, amount_usd, date — matched against statements on the Money page.">
          <ActionForm action={importDeposits} submit="Import deposits">
            <input name="file" type="file" accept=".csv,text/csv" required className="block w-full text-sm" />
            <Field label="Date received, for rows without a date" type="date" name="received_on" />
          </ActionForm>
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
                        {i.held_rows > 0 && <Badge tone="amber">{i.held_rows} held</Badge>}
                        {i.revision_rows > 0 && <Badge tone="violet">{i.revision_rows} revision</Badge>}
                        {i.layout_version && <Badge>layout v{i.layout_version}</Badge>}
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
