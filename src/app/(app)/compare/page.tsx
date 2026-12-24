import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, PageHeader, TextLink, button } from "@/components/ui";
import { dateTime, money, periodLabel } from "@/lib/format";
import type { Band, Schedule, Volumes } from "@/lib/compare";
import type { PdfField } from "@/lib/pdf-fields";
import { Compare } from "./Compare";
import { PdfReader } from "./PdfReader";
import { addBill, deleteComparison } from "./actions";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Select } from "@/components/fields";

export const metadata: Metadata = { title: "Compare schedules" };

function fromPdf(name: string, fields: PdfField[]): Schedule {
  const get = (k: string) => fields.find((f) => f.key === k)?.value ?? null, n = (k: string) => (get(k) === null || !Number.isFinite(Number(get(k))) ? null : Number(get(k)));
  const bands: Band[] = (get("tiers") ?? "").split(",").map((p) => p.trim().split(":")).filter((p) => p.length === 2).map(([u, r]) => ({ upto: u === "+" ? null : Number(u), rate: Number(r) }));
  const mode = get("tier_mode");
  return { name, pct: n("pct"), per_item: n("per_item"), monthly: n("monthly"), return_fee: n("return_fee"), returns_apply: true, tier_mode: !bands.length ? "none" : mode === "marginal" || mode === "all_volume" ? mode : "unconfirmed", bands, company_share: n("company_share") ?? 100 };
}

export default async function ComparePage({ searchParams }: { searchParams: Promise<{ open?: string; pdf?: string | string[] }> }) {
  await requireRole("owner");
  const sp = await searchParams, sb = await createClient();
  const [{ data: saved }, { data: pdfs }] = await Promise.all([sb.from("comparisons").select("id, name, inputs, complete, results, created_at").order("created_at", { ascending: false }).limit(50),
    sb.from("pdf_extractions").select("id, file_name, status, fields, supersedes, created_at").order("created_at", { ascending: false }).limit(50)]);
  const s = saved?.find((x) => x.id === sp.open); const picked = [sp.pdf ?? []].flat().map((id) => pdfs?.find((p) => p.id === id && p.status === "verified")).filter((p) => p !== undefined);
  let start = s ? { name: s.name as string, ...(s.inputs as { schedules: Schedule[]; volumes: Volumes }) } : undefined;
  if (picked.length) { const list = picked.map((p) => fromPdf(p.file_name.replace(/\.pdf$/i, ""), p.fields as PdfField[])); if (list.length < 2) list.push({ ...fromPdf("Schedule B", []), company_share: 100 }); start = { name: "", schedules: list, volumes: { volume: 100000, items: 1000, returns: 0, revenue: 0 } }; }
  const { data: bills } = s ? await sb.from("bill_checks").select("id, schedule_name, period, expected, billed, difference, bill_ref").eq("comparison_id", s.id).order("period") : { data: null };
  const over = (bills ?? []).reduce((a, x) => a + Math.max(0, Number(x.difference)), 0);
  const replaced = new Set((pdfs ?? []).filter((p) => p.status === "verified").map((p) => p.supersedes));
  return (
    <>
      <PageHeader title="Compare schedules" description="Work out what each pricing schedule would leave the company. It runs in your browser, also offline, and changes nothing in the CRM." />
      <Compare key={`${sp.open}${sp.pdf}`} start={start} />
      {s && (
        <Card title="Check the first bills" className="mt-8" description={`Once a schedule is accepted, check at least the first two bills against it. ${bills?.length ?? 0} checked so far.${over > 0 ? ` Overcharged in total: ${money(over)}.` : ""}`}>
          <DataTable head={["Month", "Schedule", ">Expected", ">Billed", ">Difference", "Bill"]} empty="No bill checked yet"
            rows={(bills ?? []).map((b) => [periodLabel(b.period), b.schedule_name, money(b.expected), money(b.billed), <Badge key="d" tone={Number(b.difference) === 0 ? "green" : "amber"}>{money(b.difference)}</Badge>, b.bill_ref])} />
          <ActionForm action={addBill.bind(null, s.id)} submit="Check bill" variant="secondary" className="mt-5 grid gap-3 border-t border-slate-100 pt-5 sm:grid-cols-4">
            <Field label="Schedule"><Select name="schedule" required empty="Choose…" options={(s.inputs as { schedules: Schedule[] }).schedules.map((x) => [x.name, x.name] as const)} /></Field>
            <Field label="Month" type="month" name="month" required /><Field label="Billed" name="billed" inputMode="decimal" required /><Field label="Bill and page" name="bill_ref" required minLength={2} />
            <Field label="Volume on the bill" name="volume" inputMode="decimal" /><Field label="Items on the bill" name="items" inputMode="decimal" /><Field label="Returns on the bill" name="returns" inputMode="decimal" />
          </ActionForm>
        </Card>)}
      <div className="mt-8 grid gap-6 lg:grid-cols-2">
        <Card title="Read a schedule from a PDF" description="The file stays on this computer. You check every value before it can be used."><PdfReader previous={(pdfs ?? []).filter((p) => p.status === "verified").map((p) => ({ id: p.id, file_name: p.file_name }))} />
          {!!pdfs?.length && <form className="mt-5 border-t border-slate-100 pt-4"><ul className="space-y-2 text-sm">{pdfs.map((p) => <li key={p.id} className="flex items-center gap-2">{p.status === "verified" && !replaced.has(p.id) ? <input type="checkbox" name="pdf" value={p.id} aria-label={`Use ${p.file_name}`} /> : <span className="w-3.5" />}<TextLink href={`/compare/pdf/${p.id}`}>{p.file_name}</TextLink><Badge tone={p.status === "verified" ? "green" : "amber"}>{replaced.has(p.id) ? "replaced" : p.status === "verified" ? "verified" : "to check"}</Badge></li>)}</ul><button className={button("secondary", "mt-3")}>Use the ticked schedules</button></form>}</Card>
        <Card title="Saved comparisons"><ul className="space-y-2 text-sm">{(saved ?? []).map((x) => { const r = x.results as { winner: string | null }; return <li key={x.id} className="flex items-center justify-between gap-2"><span><TextLink href={`/compare?open=${x.id}`}>{x.name}</TextLink> <span className="text-xs text-slate-500">{x.complete ? r.winner ? `${r.winner} leads` : "same result" : "not complete"} · {dateTime(x.created_at)}</span></span><form action={deleteComparison.bind(null, x.id)}><button className={button("ghost", "px-2 py-1 text-xs")}>Delete</button></form></li>; })}{!saved?.length && <li className="text-slate-500">Nothing saved yet</li>}</ul></Card>
      </div>
    </>
  );
}
