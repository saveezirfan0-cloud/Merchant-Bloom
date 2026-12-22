import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { RowsEditor } from "@/components/RowsEditor";
import { Alert, Badge, Card, PageHeader, TextLink, button } from "@/components/ui";
import { dateOnly, money, words } from "@/lib/format";
import { BRANDS, CARDS, MODELS, TIERS } from "@/lib/lists";
import { programOptions } from "@/lib/people";
import { today } from "@/lib/time";
import { ScheduleForm } from "./ScheduleForm";

export const metadata: Metadata = { title: "Rates and calculators" };
const COUNTS = [["authorizations", "Authorizations"], ["batches", "Batches"], ["returns", "Returns"], ["chargebacks", "Chargebacks"], ["ach_count", "ACH items"], ["ach_volume", "ACH volume"], ["ach_returns", "ACH returns"], ["ach_unauthorized", "ACH unauthorized"], ["ach_notices", "ACH notices"]] as const;
type SP = Record<string, string | undefined>;
type Priced = { schedule: string; version: number; source: string; source_date: string; lines: { fee: string; label: string; basis: string; amount: number; waived?: boolean }[]; total: number | null; known_total: number; complete: boolean; issues: string[] };
type Solved = { result: "solved" | "impossible" | "inconclusive"; missing?: string[]; best_possible?: number; max_fee?: number; fees?: number; before_share?: number; partner?: number; retained?: number };

/** The numbers live in the address, so a comparison can be reopened. Nothing is saved and nothing is sent. */
export default async function Rates({ searchParams }: { searchParams: Promise<SP> }) {
  const s = await requireRole("owner", "staff"), sp = await searchParams, sb = await createClient(), n = (k: string) => { const v = sp[k]?.replace(/[$,\s]/g, ""); return v && /^\d+(\.\d+)?$/.test(v) ? Number(v) : null; };
  let sales: Record<string, string>[] = []; try { const x = JSON.parse(sp.sales ?? "[]"); if (Array.isArray(x)) sales = x.slice(0, 40); } catch { /* start again */ }
  const clean = sales.map((r) => ({ ...r, volume: r.volume?.replace(/[$,]/g, "") || null, count: r.count?.replace(/,/g, "") || null, interchange: r.interchange?.replace(/[$,]/g, "") || null }));
  const picked = [sp.a, sp.b, sp.c].filter((x): x is string => Boolean(x)), activity = { on: sp.on || today(), sales: clean, ...Object.fromEntries(COUNTS.map(([k]) => [k, n(k)])) };
  const [{ data: list }, programs, solved, ...priced] = await Promise.all([sb.from("rate_schedules").select("*").order("created_at", { ascending: false }), programOptions(), sp.items !== undefined ? sb.rpc("solve_item_fee", { p_items: n("items"), p_eligible: n("eligible"), p_partner_pct: n("partner"), p_target: n("target") }) : null, ...picked.map((id) => sb.rpc("price_activity", { p_schedule: id, p_activity: activity }))]);
  const prog = (id: string) => programs.find((p) => p.id === id)?.label ?? "Private program", all = list ?? [], choice = all.filter((x) => x.status !== "superseded").map((x) => [x.id, `${prog(x.program_id)}: ${x.name} v${x.version}${x.status === "draft" ? " (draft)" : ""}`] as const), r = solved?.data as Solved | undefined;
  return (
    <>
      <PageHeader title="Rates and calculators" description="Schedules keep every fee with its source and version. The calculators show their working, and say so when something is unknown. Nothing here changes a merchant's pricing." />
      <div className="space-y-6">
        <Card title="Schedules" padded={false}><DataTable head={["Schedule", "Program", "Model", "Valid", "Status"]} empty="No schedules yet" rows={all.map((x) => [<div key="n"><TextLink href={`/rates/${x.id}`}>{x.name}</TextLink> v{x.version}<Muted>{x.side === "buy" ? "Buy rates" : "Merchant rates"}</Muted></div>, prog(x.program_id), MODELS.find((m) => m[0] === x.model)?.[1], `${dateOnly(x.effective_from)}${x.effective_to ? ` to ${dateOnly(x.effective_to)}` : ""}`, <Badge key="s" tone={x.status === "approved" ? "green" : x.status === "draft" ? "amber" : "gray"}>{x.status}</Badge>])} /></Card>
        <Card title="Compare up to three programs on the same activity" description="Interchange plus needs the interchange amount from the statement."><form className="space-y-4">
          <div className="grid gap-3 sm:grid-cols-4">{(["a", "b", "c"] as const).map((k, i) => <Field key={k} label={`Schedule ${i + 1}`}><Select name={k} required={k === "a"} empty={k === "a" ? "Choose…" : "None"} options={choice} defaultValue={sp[k]} /></Field>)}<Field label="On" type="date" name="on" defaultValue={sp.on ?? today()} /></div>
          <RowsEditor name="sales" add="Add a line" initial={sales} columns={[{ key: "brand", label: "Brand", type: "select", options: BRANDS.slice(1) }, { key: "card", label: "Card", type: "select", options: CARDS.slice(1) }, { key: "tier", label: "Tier", type: "select", options: TIERS.slice(1) }, { key: "volume", label: "Volume $", type: "number" }, { key: "count", label: "Transactions", type: "number" }, { key: "interchange", label: "Interchange $", type: "number" }]} />
          <div className="grid grid-cols-3 gap-3 sm:grid-cols-5">{COUNTS.map(([k, l]) => <Field key={k} label={l} name={k} inputMode="decimal" defaultValue={sp[k] ?? ""} />)}</div>
          <button className={button()}>Calculate</button></form>
          {!!priced.length && <div className="mt-6 grid gap-4 lg:grid-cols-3">{priced.map((x, i) => { const p = x.data as Priced | null; return p ? <section key={i} className="rounded-xl border border-slate-200 p-4"><h3 className="font-semibold">{p.schedule} v{p.version}</h3><Muted>{p.source}, {dateOnly(p.source_date)}</Muted>
            <p className="my-3 text-2xl font-semibold tabular-nums">{p.complete ? money(p.total) : "Incomplete"}</p>{!p.complete && <Alert tone="amber" title={`Known part: ${money(p.known_total)}`}>{p.issues.join(". ")}.</Alert>}
            <dl className="mt-3 space-y-2 text-sm">{p.lines.map((l, j) => <div key={j} className="flex justify-between gap-3"><dt>{words(l.label)}<Muted>{l.basis}{l.waived ? ", waived" : ""}</Muted></dt><dd className="tabular-nums">{money(l.amount)}</dd></div>)}</dl></section> : <Alert key={i} tone="red">{x.error?.message ?? "Not available"}</Alert>; })}</div>}
        </Card>
        <Card title="Highest fee that still leaves a target" description="Works backwards from what you want to keep after the partner's share."><form className="flex flex-wrap items-end gap-3">
          <Field label="Successful items" name="items" inputMode="numeric" defaultValue={sp.items ?? ""} /><Field label="Eligible amount before the fee" name="eligible" inputMode="decimal" defaultValue={sp.eligible ?? ""} /><Field label="Partner share %" name="partner" inputMode="decimal" defaultValue={sp.partner ?? ""} /><Field label="You want to keep" name="target" inputMode="decimal" defaultValue={sp.target ?? ""} /><button className={button()}>Solve</button></form>
          {r && <div className="mt-4">{r.result === "solved" ? <Alert tone="green" title={`At most $${r.max_fee} an item`}>Fees {money(r.fees)}, {money(r.before_share)} left before the share, {money(r.partner)} to the partner, {money(r.retained)} kept.</Alert> : r.result === "impossible" ? <Alert tone="red" title="Not possible">Even with no fee, {money(r.best_possible)} is the most that can be kept.</Alert> : <Alert tone="amber" title="Cannot be worked out">Missing: {r.missing?.join(", ")}.</Alert>}</div>}</Card>
        {s.isOwner && <Card title="New schedule"><ScheduleForm programs={programs.map((p) => [p.id, p.label] as const)} day={today()} /></Card>}
      </div>
    </>
  );
}
