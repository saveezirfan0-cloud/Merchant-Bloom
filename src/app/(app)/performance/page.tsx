import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, Stat, TextLink, button, cx, input } from "@/components/ui";
import { dateOnly, money, periodLabel } from "@/lib/format";
import { thisMonth, today } from "@/lib/time";
import { bucketLabel } from "@/lib/lists";
import { confirmCosts, saveValuation } from "./actions";

export const metadata: Metadata = { title: "Performance" };
type P = { processor_id: string; processor: string; pending: number; live: number; suspended: number; closed: number; submitted: number; submitted_live_pct: number | null; attrition_pct: number | null; scope: string; volume: number | null; transactions: number | null; gross: number | null; shares: number | null; retained: number | null; costs: number | null; deposited: number | null; statement_on: string | null; deposit_on: string | null };
type I = { iso_partner_id: string; partner: string; scope: string; accounts: number; gross: number | null; partner_share: number | null; other_shares: number | null; retained: number | null; held: number; paid: number; carried: number | null; direct_costs: number | null; unconfirmed_months: number; contribution: number | null };
type V = { value: number | null; reason?: string; monthly: number; coverage_pct: number | null; from: string; to: string; missing: { processor: string; month: string }[]; warnings: string[]; note: string; concentration: Record<string, { name: string; pct: number } | null> };
const SCOPES = [["month", "This month"], ["prior", "Month before"], ["year", "Year to date"], ["lifetime", "Lifetime"]] as const;
const m = (v: number | null) => (v == null ? <span className="text-slate-500">unknown</span> : money(v));

export default async function Performance({ searchParams }: { searchParams: Promise<Record<string, string | undefined>> }) {
  const s = await requireRole("owner"), sp = await searchParams, sb = await createClient(), month = /^\d{4}-\d{2}$/.test(sp.month ?? "") ? `${sp.month}-01` : thisMonth(-1), scope = SCOPES.some((x) => x[0] === sp.scope) ? sp.scope! : "month", months = Number(sp.months ?? 6), multiple = Number(sp.multiple);
  const run = s.isPrivateOwner && sp.multiple && Number.isFinite(multiple);
  const [{ data: pr, error }, { data: iso }, { data: done }, { data: saved }, { data: states }, val] = await Promise.all([sb.rpc("processor_performance", { p_month: month }), sb.rpc("partner_performance", { p_month: month }), sb.from("direct_cost_confirmations").select("iso_partner_id, note").eq("period", month), sb.from("portfolio_valuations").select("*").order("id", { ascending: false }).limit(5), sb.rpc("processor_states"), run ? sb.rpc("value_portfolio", { p_as_of: sp.as_of || today(), p_months: months, p_multiple: multiple, p_source: sp.source || "Not stated", p_save: false }) : null]);
  const rows = ((pr ?? []) as P[]).filter((x) => x.scope === scope), partners = ((iso ?? []) as I[]).filter((x) => x.scope === scope), v = val?.data as V | null;
  const sum = (k: "volume" | "gross" | "shares" | "retained") => { const x = rows.map((r) => r[k]).filter((y): y is number => y != null); return x.length ? x.reduce((a, b) => a + Number(b), 0) : null; };
  const count = (id: string, b: string) => Number(((states ?? []) as { processor_id: string; bucket: string; applications: number }[]).find((x) => x.processor_id === id && x.bucket === b)?.applications ?? 0);
  const url = (q: Record<string, string>) => `/performance?${new URLSearchParams({ month: month.slice(0, 7), scope, ...q })}`;
  return (
    <>
      <PageHeader title="Performance" description="Per processor and per ISO, from the same corrected statement lines the books use. Unknown stays unknown; it is never shown as zero."
        actions={<form className="flex gap-2"><input type="hidden" name="scope" value={scope} /><input type="month" name="month" aria-label="Month" defaultValue={month.slice(0, 7)} className={input} /><button className={button("secondary")}>Show</button></form>} />
      <div className="mb-6 flex flex-wrap gap-1">{SCOPES.map(([k, l]) => <Link key={k} href={url({ scope: k })} className={cx("rounded-lg px-3 py-1.5 text-sm", k === scope ? "bg-slate-900 text-white" : "text-slate-600 hover:bg-slate-100")}>{l}</Link>)}</div>
      {error && <Alert tone="red">{error.message}</Alert>}
      <div className="mb-6 grid grid-cols-2 gap-4 lg:grid-cols-4"><Stat label="Volume" value={m(sum("volume"))} hint={periodLabel(month)} /><Stat label="Gross residual" value={m(sum("gross"))} /><Stat label="Partner shares" value={m(sum("shares"))} /><Stat accent label="Retained by the company" value={m(sum("retained"))} /></div>
      <div className="space-y-6">
        <Card title="Processors" padded={false}><DataTable head={["Processor", "Accounts", ">Volume", ">Gross", ">Shares", ">Retained", ">Costs", ">Deposited", "Dates"]} empty="No processors" rows={rows.map((r) => [<div key="n"><TextLink href="/processors">{r.processor}</TextLink><Muted>{r.submitted} submitted{r.submitted_live_pct != null ? `, ${r.submitted_live_pct}% live` : ""}</Muted></div>, <div key="a" className="text-xs">{r.live} live, {r.pending} not live<Muted>{["with_processor", "pending_issuance", "approved_not_live", "unverified"].map((b) => <span key={b} className="block"><TextLink href={`/applications?stage=${b}&processor=${r.processor_id}`}>{bucketLabel(b)}: {count(r.processor_id, b)}</TextLink></span>)}</Muted><Muted>{r.suspended} suspended, {r.closed} closed{r.attrition_pct != null ? `, ${r.attrition_pct}% lost in a year` : ""}</Muted></div>,
          <div key="v">{m(r.volume)}<Muted>{r.transactions ?? "?"} items</Muted></div>, m(r.gross), m(r.shares), m(r.retained), m(r.costs), m(r.deposited), <div key="d" className="text-xs">Statement {dateOnly(r.statement_on)}<Muted>Deposit {dateOnly(r.deposit_on)}</Muted></div>])} /></Card>
        <Card title="ISO profitability" description="Contribution is what the company keeps after shares and direct costs. It is shown only when the month's direct costs are confirmed complete." padded={false}><DataTable head={["ISO", ">Accounts", ">Gross", ">ISO share", ">Other shares", ">Retained", ">Direct costs", ">Contribution", ""]} empty="No ISOs" rowKeys={partners.map((r) => r.iso_partner_id)} rows={partners.map((r) => { const ok = done?.find((x) => x.iso_partner_id === r.iso_partner_id); return [<div key="n"><TextLink href={`/partners/iso/${r.iso_partner_id}`}>{r.partner}</TextLink><Muted>held {money(r.held)}, paid {money(r.paid)}{r.carried ? `, carried ${money(r.carried)}` : ""}</Muted></div>, r.accounts, m(r.gross), m(r.partner_share), m(r.other_shares), m(r.retained), m(r.direct_costs),
          r.contribution == null ? <Badge key="c" tone="amber">{r.unconfirmed_months ? `${r.unconfirmed_months} month(s) not confirmed` : "unknown"}</Badge> : <b key="c" className={Number(r.contribution) < 0 ? "text-rose-700" : ""}>{money(r.contribution)}</b>,
          scope === "month" ? ok ? <ActionForm key="x" action={confirmCosts.bind(null, r.iso_partner_id, month)} submit="Undo" variant="ghost"><input type="hidden" name="undo" value="1" /></ActionForm> : <ActionForm key="x" action={confirmCosts.bind(null, r.iso_partner_id, month)} inline submit="Confirm costs" variant="ghost"><input name="note" required minLength={3} placeholder="Checked against" aria-label="Checked against" className={input + " h-8 w-32 text-xs"} /></ActionForm> : null]; })} /></Card>
        <Card title="Portfolio value" description="An estimate from recorded income and a multiple you choose. It is not an offer or an appraisal.">
          {!s.isPrivateOwner ? <Alert tone="amber">Only the designated owner, signed in with two steps, can use this.</Alert> : <>
            <form className="flex flex-wrap items-end gap-3"><input type="hidden" name="month" value={month.slice(0, 7)} /><input type="hidden" name="scope" value={scope} /><Field label="As of" type="date" name="as_of" defaultValue={sp.as_of ?? today()} /><Field label="Months averaged" type="number" min={1} max={24} name="months" defaultValue={months} /><Field label="Multiple" name="multiple" inputMode="decimal" required defaultValue={sp.multiple ?? ""} placeholder="e.g. 30" /><Field label="Where the multiple comes from" name="source" defaultValue={sp.source ?? ""} /><button className={button()}>Estimate</button></form>
            {val?.error && <div className="mt-4"><Alert tone="red">{val.error.message}</Alert></div>}
            {v && (v.value == null ? <div className="mt-4"><Alert tone="amber">{v.reason}</Alert></div> : <div className="mt-6"><div className="grid grid-cols-2 gap-4 lg:grid-cols-4"><Stat accent label="Estimate" value={money(v.value)} hint={`${multiple} × ${money(v.monthly)}`} /><Stat label="Months used" value={months} hint={`${periodLabel(v.from)} to ${periodLabel(v.to)}`} /><Stat label="Statements found" value={v.coverage_pct == null ? "—" : `${v.coverage_pct}%`} hint={`${v.missing.length} missing`} /><Stat label="Largest merchant" value={v.concentration.largest_merchant ? `${v.concentration.largest_merchant.pct}%` : "—"} hint={v.concentration.largest_merchant?.name} /></div>
              {!!v.warnings.length && <div className="mt-4"><Alert tone="amber" title="Read this first">{v.warnings.join(". ")}.</Alert></div>}<Muted>{v.note}</Muted><ActionForm className="mt-4" action={saveValuation.bind(null, { asOf: sp.as_of || today(), months, multiple, source: sp.source || "Not stated" })} submit="Save this estimate" variant="secondary" /></div>)}</>}
          {!!saved?.length && <ul className="mt-4 space-y-1 text-xs text-slate-600">{saved.map((x) => <li key={x.id}>{dateOnly(x.as_of)}: {money((x.result as V).value)} at {x.multiple}×, {x.basis_source}</li>)}</ul>}
        </Card>
      </div>
    </>
  );
}
