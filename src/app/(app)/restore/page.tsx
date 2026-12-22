import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Alert, Card, PageHeader, button, table } from "@/components/ui";
import { count, dateTime } from "@/lib/format";

export const metadata: Metadata = { title: "Restore check" };

export default async function RestorePage() {
  const s = await requireRole("owner");
  if (!s.isPrivateOwner) redirect("/dashboard");
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("data_manifest");
  const rows = (data ?? []) as { table_name: string; row_count: number; content_hash: string }[];
  const generated = new Date().toISOString();
  const json = JSON.stringify({ generated_at: generated, tables: rows }, null, 2);

  return (
    <>
      <PageHeader title="Restore check" description="Row counts and a content fingerprint for every business table. Download it before a backup, then compare after a restore: every line must match." />
      {error && <Alert tone="red">{error.message}</Alert>}
      <div className="mb-4">
        <a download={`manifest-${generated.slice(0, 10)}.json`} href={`data:application/json;charset=utf-8,${encodeURIComponent(json)}`} className={button("secondary")}>Download manifest (JSON)</a>
        <span className="ml-3 text-xs text-slate-500">Generated {dateTime(generated)}</span>
      </div>
      <Card padded={false}>
        <table className={table.table + " w-full"}>
          <thead><tr><th className={table.th}>Table</th><th className={table.thRight}>Rows</th><th className={table.th}>Content fingerprint</th></tr></thead>
          <tbody>{rows.map((r) => (
            <tr key={r.table_name}><td className={table.td}>{r.table_name}</td><td className={table.tdRight}>{count(r.row_count)}</td><td className={table.td + " font-mono text-xs"}>{r.content_hash}</td></tr>
          ))}</tbody>
        </table>
      </Card>
    </>
  );
}
