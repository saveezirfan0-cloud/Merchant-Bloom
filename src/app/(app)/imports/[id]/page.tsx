import type { Metadata } from "next";
import { lineTypeLabel } from "@/lib/csv";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Alert, Badge, Card, EmptyState, PageHeader, Stat, TextLink, table } from "@/components/ui";
import { VoidImportForm } from "./VoidImportForm";
import { dateTime, money, periodLabel } from "@/lib/format";
import { importColumns, type ImportIssue, type ResidualImport, type ResidualRow } from "@/lib/types";

export const metadata: Metadata = { title: "Import" };

const issueTone = { error: "red", duplicate: "amber", new_merchant: "blue" } as const;

export default async function ImportDetail({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const { data: imp } = await supabase.from("residual_imports").select(importColumns).eq("id", id).maybeSingle<ResidualImport>();
  if (!imp) notFound();
  const [{ data: linesRaw }, { data: by }, { data: voider }, { data: lock }, { data: issuesRaw }] = await Promise.all([
    supabase.from("residuals_view").select("*").eq("import_id", id).order("source_row"),
    imp.imported_by ? supabase.from("profiles").select("full_name, email").eq("id", imp.imported_by).maybeSingle() : Promise.resolve({ data: null }),
    imp.voided_by ? supabase.from("profiles").select("full_name, email").eq("id", imp.voided_by).maybeSingle() : Promise.resolve({ data: null }),
    supabase.from("period_locks").select("period").eq("period", imp.period).maybeSingle(),
    supabase.rpc("import_issues", { p_import_id: id }),
  ]);
  const { data: hidden } = s.isPrivateOwner ? await supabase.from("import_private_parts").select("total_rows, inserted_rows, held_rows, control_total, added_total").eq("import_id", id).maybeSingle() : { data: null };
  const voided = Boolean(imp.voided_at);
  const lines = (linesRaw ?? []) as ResidualRow[], issues = (issuesRaw ?? []) as ImportIssue[];

  return (
    <>
      <PageHeader eyebrow={<TextLink href="/imports">← Imports</TextLink>} title={imp.file_name}
        description={<>{imp.processor} · {periodLabel(imp.period)} · imported {dateTime(imp.created_at)}{by ? ` by ${by.full_name ?? by.email}` : ""} · <span className="break-all font-mono text-xs">sha256 {imp.file_sha256}</span></>} />
      <div className="mb-6 flex flex-wrap gap-2 text-sm text-slate-600">
        <Badge>control total {money((imp as unknown as { control_total: number | null }).control_total ?? imp.inserted_amount)}</Badge>
        {(imp as unknown as { layout_version: number | null }).layout_version && <Badge>layout v{(imp as unknown as { layout_version: number }).layout_version}</Badge>}
        <a href={`/api/import-file/${imp.id}`} className="font-medium text-emerald-700 hover:underline">Download original file</a>
      </div>
      {hidden && <div className="mb-6"><Alert tone="blue" title="This file also has private accounts">Only you see this. Not counted below: {hidden.total_rows} row(s), {hidden.inserted_rows} added ({money(hidden.added_total)}), {hidden.held_rows} held. Private part of the control total: {money(hidden.control_total)}.</Alert></div>}
      {voided && (
        <div className="mb-6">
          <Alert tone="amber" title={`Voided ${dateTime(imp.voided_at)}${voider ? ` by ${voider.full_name ?? voider.email}` : ""}`}>
            Reason: {imp.void_reason}. The {imp.inserted_rows} line{imp.inserted_rows === 1 ? "" : "s"} from this file are kept for the audit trail but excluded from every total, statement and export.
          </Alert>
        </div>
      )}
      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-5">
        <Stat label="Rows in file" value={imp.total_rows} />
        <Stat accent label="Added" value={imp.inserted_rows} hint={money(imp.inserted_amount)} />
        <Stat label="Duplicates skipped" value={imp.duplicate_rows} />
        <Stat label="Rejected" value={imp.error_rows} />
        <Stat label="New merchants" value={imp.new_merchants} />
      </div>

      {issues.length > 0 && (
        <Card title="Row notes" className="mt-6" padded={false}>
          <table className={table.table + " w-full"}>
            <thead><tr><th className={table.th}>Row</th><th className={table.th}>MID</th><th className={table.th}>Type</th><th className={table.th}>Detail</th></tr></thead>
            <tbody>
              {issues.map((x, i) => (
                <tr key={i}>
                  <td className={table.td}>{x.row ?? "—"}</td>
                  <td className={table.td + " font-mono text-xs"}>{x.mid ?? "—"}</td>
                  <td className={table.td}><Badge tone={issueTone[x.type as keyof typeof issueTone] ?? "gray"}>{x.type.replace("_", " ")}</Badge></td>
                  <td className={table.td}>{x.message}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </Card>
      )}

      {!voided && (
        <Card title="Residual lines created by this import" className="mt-6" padded={false}>
        {lines.length ? (
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>Row</th><th className={table.th}>Merchant</th><th className={table.th}>ISO partner</th><th className={table.thRight}>Volume</th><th className={table.thRight}>Original</th><th className={table.thRight}>Current</th></tr></thead>
              <tbody>
                {lines.map((l) => (
                  <tr key={l.id} className={table.row}>
                    <td className={table.td}>{l.source_row ?? "—"}</td>
                    <td className={table.td}><TextLink href={`/residuals/${l.id}`}>{l.dba_name}</TextLink><div className="font-mono text-xs text-slate-500">{l.mid}{l.line_type !== "residual" && <span className="ml-2 font-sans text-slate-500">· {lineTypeLabel(l.line_type)}</span>}</div></td>
                    <td className={table.td}>{l.iso_partner_name ?? <Badge tone="amber">Unassigned</Badge>}{(l as { held?: boolean }).held && <Badge tone="amber" className="ml-2">held for review</Badge>}</td>
                    <td className={table.tdRight}>{money(l.volume)}</td>
                    <td className={table.tdRight}>{money(l.original_amount)}</td>
                    <td className={table.tdRight}>{money(l.current_amount)}{l.correction_count > 0 && <Badge tone="amber" className="ml-2">corrected</Badge>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : <EmptyState title="No lines were added by this import">All rows were duplicates or rejected.</EmptyState>}
        </Card>
      )}

      {s.isOwner && !voided && (
        <Card title="Void this import" className="mt-6">
          {lock ? <Alert tone="blue">{periodLabel(imp.period)} is closed. Reopen it in Settings before voiding.</Alert> : <VoidImportForm importId={imp.id} />}
        </Card>
      )}
    </>
  );
}
