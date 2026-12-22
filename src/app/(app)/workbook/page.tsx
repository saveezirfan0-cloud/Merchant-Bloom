import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, Field, Muted } from "@/components/fields";
import { Pager, pageOf } from "@/components/Pager";
import { Alert, Badge, Card, EmptyState, PageHeader, button, cx, input } from "@/components/ui";
import { dateTime } from "@/lib/format";
import { sheetsReady } from "@/lib/server/drive";
import { decideRow, refreshNow, saveSource } from "./actions";

export const metadata: Metadata = { title: "Processor workbook" };
const SIZE = 40;
type Src = { id: string; name: string; file_ref: string; tab: string; key_column: string; columns: string[]; every_hours: number; enabled: boolean; last_try_at: string | null; last_ok_at: string | null; last_error: string | null };
type Row = { id: number; row_key: string; current: Record<string, string> | null; incoming: Record<string, string> | null; state: string; private: boolean; comment: string | null; edited: Record<string, string>; version: number };

export default async function Workbook({ searchParams }: { searchParams: Promise<{ source?: string; view?: string; page?: string }> }) {
  const s = await requireRole("owner", "staff"), sp = await searchParams, page = pageOf(sp.page), sb = await createClient(), { data: list } = await sb.from("sheet_sources").select("*").order("name"), sources = (list ?? []) as Src[], src = sources.find((x) => x.id === sp.source) ?? sources[0];
  let q = sb.from("sheet_rows").select("*", { count: "exact" }).eq("source_id", src?.id ?? "00000000-0000-0000-0000-000000000000").order("row_key").range((page - 1) * SIZE, page * SIZE - 1);
  if (sp.view === "review") q = q.neq("state", "accepted");
  const { data, count } = await q, rows = (data ?? []) as Row[], { data: old } = rows.length ? await sb.from("sheet_row_versions").select("row_id, version, at").in("row_id", rows.map((r) => r.id)).order("version", { ascending: false }) : { data: [] };
  const stale = src && (!src.last_ok_at || Date.now() - Date.parse(src.last_ok_at) > src.every_hours * 2 * 3_600_000);
  const form = (x?: Src) => <ActionForm action={saveSource.bind(null, x?.id ?? null)} submit={x ? "Save" : "Add"} variant="secondary" resetOnOk={false}><div className="grid gap-3 sm:grid-cols-3"><Field label="Name" name="name" required defaultValue={x?.name} /><Field label="Google Sheet link" name="file_ref" required defaultValue={x?.file_ref} hint="Shared read-only with the CRM's account" /><Field label="Tab" name="tab" required defaultValue={x?.tab} /><Field label="Column that names each row" name="key_column" required defaultValue={x?.key_column} /><Field label="Approved columns, separated by commas" name="columns" required defaultValue={x?.columns.join(", ")} /><Field label="Read every (hours)" type="number" min={1} max={168} name="every_hours" defaultValue={x?.every_hours ?? 24} /></div><Check name="enabled" defaultChecked={x?.enabled}>Read automatically</Check></ActionForm>;
  return (
    <>
      <PageHeader title="Processor workbook" description="A read-only copy of the approved columns of the company's Google Sheet. New values wait for the owner; your own edits here are never overwritten silently, and nothing is written back." actions={src && s.isPrivateOwner ? <ActionForm action={refreshNow.bind(null, src.id)} submit="Read now" variant="secondary" /> : undefined} />
      {!sheetsReady() && <div className="mb-6"><Alert tone="amber" title="Google is not connected">The last accepted values stay available.</Alert></div>}
      {src && (src.last_error || stale) && <div className="mb-6"><Alert tone={src.last_error ? "red" : "amber"} title={src.last_error ? "The last read failed" : "This copy is old"}>{src.last_error} Last good read: {dateTime(src.last_ok_at)}.</Alert></div>}
      {src && <div className="mb-4 flex flex-wrap gap-1">{sources.map((x) => <Link key={x.id} href={`/workbook?source=${x.id}`} className={cx("rounded-lg px-3 py-1.5 text-sm", x.id === src.id ? "bg-slate-900 text-white" : "hover:bg-slate-100")}>{x.name}</Link>)}<Link href={`/workbook?source=${src.id}${sp.view ? "" : "&view=review"}`} className={cx("rounded-lg border px-3 py-1.5 text-sm", sp.view ? "border-amber-400 bg-amber-50" : "border-slate-200")}>{sp.view ? "Show every row" : "Only what needs review"}</Link></div>}
      <div className="space-y-4">{!rows.length && <Card><EmptyState title={src ? "Nothing to show" : "No workbook connected"}>{src ? "" : "The designated owner adds the sheet below."}</EmptyState></Card>}
        {rows.map((r) => { const cols = src!.columns, versions = (old ?? []).filter((v) => v.row_id === r.id && v.version !== r.version); return (
          <Card key={r.id} title={<span className="flex flex-wrap items-center gap-2">{r.row_key}<Badge tone={r.state === "accepted" ? "green" : r.state === "conflict" || r.state === "missing" ? "red" : "amber"}>{{ new: "new row", changed: "changed in the sheet", missing: "gone from the sheet", conflict: "both sides changed", accepted: "accepted" }[r.state] ?? r.state}</Badge>{r.private && <Badge tone="violet">private</Badge>}</span>}>
            <dl className="grid gap-x-6 gap-y-2 text-sm sm:grid-cols-3">{cols.map((c) => { const now = r.current?.[c] ?? "", next = r.incoming?.[c], diff = r.incoming && next !== now; return <div key={c}><dt className="text-xs text-slate-500">{c}{c in r.edited && " (edited here)"}</dt><dd>{diff ? <>{r.current && <span className="mr-2 text-slate-500 line-through">{now || "empty"}</span>}<b className="text-amber-800">{next || "empty"}</b></> : now || "—"}</dd></div>; })}</dl>
            {r.comment && <Muted>Comment: {r.comment}</Muted>}
            <div className="mt-4 flex flex-wrap items-start gap-4 border-t border-slate-100 pt-3">
              {s.isOwner && r.state !== "accepted" && <ActionForm action={decideRow.bind(null, r.id)} submit={null} inline>{r.incoming && <button name="action" value="accept" className={button("primary", "px-3 py-1.5 text-xs")}>Accept the sheet&apos;s values</button>}{r.current && <button name="action" value="keep" className={button("secondary", "px-3 py-1.5 text-xs")}>Keep ours</button>}</ActionForm>}
              <ActionForm action={decideRow.bind(null, r.id)} submit="Save comment" variant="ghost" inline resetOnOk={false}><input type="hidden" name="action" value="comment" /><input name="comment" defaultValue={r.comment ?? ""} aria-label={`Comment on ${r.row_key}`} placeholder="Comment" className={input + " h-9 w-56 text-sm"} /></ActionForm>
              {s.isOwner && r.current && <details><summary className="cursor-pointer py-2 text-xs font-medium text-emerald-700">Edit here</summary><ActionForm action={decideRow.bind(null, r.id)} submit="Save" variant="secondary" resetOnOk={false}><input type="hidden" name="action" value="edit" /><div className="grid gap-2 sm:grid-cols-3">{cols.map((c) => <div key={c}><input type="hidden" name={`was:${c}`} value={r.current![c] ?? ""} /><Field label={c} name={`c:${c}`} defaultValue={r.current![c] ?? ""} /></div>)}</div></ActionForm></details>}
              {s.isOwner && !!versions.length && <details><summary className="cursor-pointer py-2 text-xs font-medium text-slate-600">Earlier versions</summary>{versions.map((v) => <ActionForm key={v.version} action={decideRow.bind(null, r.id)} submit={`Go back to version ${v.version}, ${dateTime(v.at)}`} variant="ghost"><input type="hidden" name="action" value="rollback" /><input type="hidden" name="version" value={v.version} /></ActionForm>)}</details>}</div></Card>); })}</div>
      {src && <Pager path="/workbook" query={sp} page={page} size={SIZE} total={count ?? 0} />}
      {s.isPrivateOwner && <Card title="Connection" className="mt-6">{src && <div className="mb-6">{form(src)}</div>}<details open={!src}><summary className="cursor-pointer text-sm font-medium text-emerald-700">Add a sheet</summary><div className="mt-3">{form()}</div></details></Card>}
    </>
  );
}
