import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, button, input, table } from "@/components/ui";
import { dateTime } from "@/lib/format";

export const metadata: Metadata = { title: "Audit log" };
const PAGE = 100;

type Entry = { id: number; actor_email: string | null; action: string; table_name: string; record_id: string | null; old_data: Record<string, unknown> | null; new_data: Record<string, unknown> | null; created_at: string };

const IGNORED = new Set(["updated_at", "created_at"]);
function changes(e: Entry): string {
  if (e.table_name === "app") {
    const d = e.new_data ?? {};
    if (e.action === "export") return `${d.kind ?? "data"} export · ${d.rows ?? "?"} rows${d.period ? ` · ${d.period}` : ""}`;
    if (e.action === "sign_in_failed") return `Reason: ${d.reason ?? "unknown"}`;
    if (e.action === "access_denied") return `${d.path ?? "a page"}: ${/row-level security|permission denied for/i.test(String(d.reason)) ? "no permission for this step" : d.reason ?? "not permitted"}`;
    return "";
  }
  if (e.action === "insert") {
    const d = e.new_data ?? {};
    if (e.table_name === "residual_corrections") return `${d.previous_amount} → ${d.corrected_amount}: “${d.reason}”`;
    if (e.table_name === "residual_imports") return `${d.file_name}`;
    if (e.table_name === "correction_requests") return `Proposed ${d.amount_at_request} → ${d.proposed_amount}: “${d.reason}”`;
    if (e.table_name === "merchant_change_requests") {
      return [d.change_iso ? "ISO reassignment" : null, d.change_split ? `split → ${d.new_split_pct_override ?? "default"}` : null]
        .filter(Boolean).join(", ") + `: “${d.reason}”`;
    }
    if (e.table_name === "period_locks") return `Closed ${String(d.period ?? "").slice(0, 7)}${d.note ? `: “${d.note}”` : ""}`;
    return String(d.dba_name ?? d.name ?? d.email ?? "");
  }
  if (e.action === "update" && e.old_data && e.new_data) {
    return Object.keys(e.new_data)
      .filter((k) => !IGNORED.has(k) && JSON.stringify(e.old_data![k]) !== JSON.stringify(e.new_data![k]))
      .map((k) => `${k}: ${JSON.stringify(e.old_data![k])} → ${JSON.stringify(e.new_data![k])}`)
      .join("; ");
  }
  return "";
}

const labels: Record<string, string> = {
  app: "Sign-ins & downloads", residual_corrections: "Correction", correction_requests: "Correction proposal",
  merchant_change_requests: "ISO / split proposal", residual_imports: "Import", merchants: "Merchant", iso_partners: "ISO partner",
  profiles: "User access", residual_lines: "Residual line", period_locks: "Month close", app_settings: "Security settings",
  merchant_notes: "Internal note",
};
const appEvents: Record<string, string> = {
  sign_in: "Signed in", sign_out: "Signed out", sign_in_failed: "Failed sign-in", export: "Downloaded export",
  password_changed: "Changed password", mfa_enrolled: "Turned on two-factor", mfa_removed: "Turned off two-factor", access_denied: "Refused",
};
function actionLabel(e: Entry) {
  if (e.table_name === "app") return appEvents[e.action] ?? e.action;
  if (e.table_name === "residual_imports" && e.action === "update" && e.new_data?.voided_at && !e.old_data?.voided_at) return "Import voided";
  if ((e.table_name === "correction_requests" || e.table_name === "merchant_change_requests") && e.action === "update") {
    return `${labels[e.table_name]} ${String(e.new_data?.status ?? "updated")}`;
  }
  if (e.table_name === "period_locks" && e.action === "delete") return "Month reopened";
  return `${labels[e.table_name] ?? e.table_name} ${e.action}`;
}
function actionTone(e: Entry) {
  if (e.action === "sign_in_failed" || e.action === "access_denied" || e.action === "delete" || e.new_data?.status === "rejected") return "red" as const;
  if (e.table_name === "app") return e.action === "export" ? ("violet" as const) : ("gray" as const);
  return e.action === "insert" ? ("green" as const) : ("blue" as const);
}

/** Streamed after the page frame: a hundred entries with their details make a large table. */
async function Entries({ sp }: { sp: { table?: string; page?: string } }) {
  const page = Math.max(1, Number(sp.page) || 1);
  const supabase = await createClient();
  let q = supabase.from("audit_log").select("*").order("id", { ascending: false }).range((page - 1) * PAGE, page * PAGE);
  if (sp.table && labels[sp.table]) q = q.eq("table_name", sp.table);
  const { data } = await q;
  const rows = (data ?? []) as Entry[];
  const more = rows.length > PAGE;

  return (
    <>
      {rows.length ? (
        <div className={table.wrap}>
          <table className={table.table + " w-full"}>
            <thead><tr><th className={table.th}>When</th><th className={table.th}>Who</th><th className={table.th}>Action</th><th className={table.th}>Detail</th></tr></thead>
            <tbody>
              {rows.slice(0, PAGE).map((e) => (
                <tr key={e.id} className={table.row + " align-top"}>
                  <td className={table.td}>{dateTime(e.created_at)}</td>
                  <td className={table.td}>{e.actor_email ?? <span className="text-slate-500">system / import</span>}</td>
                  <td className={table.td}><Badge tone={actionTone(e)}>{actionLabel(e)}</Badge></td>
                  <td className={table.td + " max-w-xl whitespace-normal break-words text-xs text-slate-600"}>{changes(e) || <span className="text-slate-500">—</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : <EmptyState title="No audit entries" />}
      <div className="flex justify-end gap-2 border-t border-slate-100 px-4 py-3">
        {page > 1 && <Link className={button("secondary")} href={`?${new URLSearchParams({ ...(sp.table ? { table: sp.table } : {}), page: String(page - 1) })}`}>Newer</Link>}
        {more && <Link className={button("secondary")} href={`?${new URLSearchParams({ ...(sp.table ? { table: sp.table } : {}), page: String(page + 1) })}`}>Older</Link>}
      </div>
    </>
  );
}

export default async function AuditPage({ searchParams }: { searchParams: Promise<{ table?: string; page?: string }> }) {
  await requireRole("owner", "staff");
  const sp = await searchParams;
  return (
    <>
      <PageHeader title="Audit log" description="Every sign-in, download, proposal, approval and change: who, when, and what changed. Append-only: entries can't be edited or deleted." />
      <Card padded={false}>
        <form className="flex gap-3 border-b border-slate-100 p-4">
          <select name="table" aria-label="Record type" defaultValue={sp.table ?? ""} className={input + " max-w-[220px]"}>
            <option value="">All record types</option>
            {Object.entries(labels).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
          <button className={button("secondary")}>Filter</button>
        </form>
        <Suspense key={`${sp.table ?? ""}|${sp.page ?? 1}`} fallback={<p className="p-6 text-sm text-slate-500">Loading entries…</p>}>
          <Entries sp={sp} />
        </Suspense>
      </Card>
    </>
  );
}
