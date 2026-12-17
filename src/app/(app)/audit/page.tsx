import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, button, input, table } from "@/components/ui";
import { dateTime } from "@/lib/format";

export const metadata: Metadata = { title: "Audit log" };
const PAGE = 100;

type Entry = { id: number; actor_email: string | null; action: string; table_name: string; record_id: string | null; old_data: Record<string, unknown> | null; new_data: Record<string, unknown> | null; created_at: string };

const IGNORED = new Set(["updated_at", "created_at"]);
function changes(e: Entry): string {
  if (e.action === "insert") {
    const d = e.new_data ?? {};
    if (e.table_name === "residual_corrections") return `${d.previous_amount} → ${d.corrected_amount}: “${d.reason}”`;
    if (e.table_name === "residual_imports") return `${d.file_name}`;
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

const labels: Record<string, string> = { residual_corrections: "Correction", residual_imports: "Import", merchants: "Merchant", iso_partners: "ISO partner", profiles: "User access", residual_lines: "Residual line" };

export default async function AuditPage({ searchParams }: { searchParams: Promise<{ table?: string; page?: string }> }) {
  await requireRole("owner", "staff");
  const sp = await searchParams;
  const page = Math.max(1, Number(sp.page) || 1);
  const supabase = await createClient();
  let q = supabase.from("audit_log").select("*").order("id", { ascending: false }).range((page - 1) * PAGE, page * PAGE);
  if (sp.table && labels[sp.table]) q = q.eq("table_name", sp.table);
  const { data } = await q;
  const rows = (data ?? []) as Entry[];
  const more = rows.length > PAGE;

  return (
    <>
      <PageHeader title="Audit log" description="Every change to merchants, partners, user access, imports and corrections — who, when, and what changed. Append-only: entries can't be edited or deleted." />
      <Card padded={false}>
        <form className="flex gap-3 border-b border-slate-100 p-4">
          <select name="table" defaultValue={sp.table ?? ""} className={input + " max-w-[220px]"}>
            <option value="">All record types</option>
            {Object.entries(labels).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
          <button className={button("secondary")}>Filter</button>
        </form>
        {rows.length ? (
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>When</th><th className={table.th}>Who</th><th className={table.th}>Action</th><th className={table.th}>Detail</th></tr></thead>
              <tbody>
                {rows.slice(0, PAGE).map((e) => (
                  <tr key={e.id} className={table.row + " align-top"}>
                    <td className={table.td}>{dateTime(e.created_at)}</td>
                    <td className={table.td}>{e.actor_email ?? <span className="text-slate-400">system / import</span>}</td>
                    <td className={table.td}><Badge tone={e.action === "insert" ? "green" : e.action === "update" ? "blue" : "red"}>{labels[e.table_name] ?? e.table_name} {e.action}</Badge></td>
                    <td className={table.td + " max-w-xl whitespace-normal break-words text-xs text-slate-600"}>{changes(e) || <span className="text-slate-400">—</span>}</td>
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
      </Card>
    </>
  );
}
