import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { Pager, pageOf } from "@/components/Pager";
import { Badge, Card, PageHeader, Stat, TextLink, cx, input } from "@/components/ui";
import { dateOnly, money, periodLabel } from "@/lib/format";
import { team } from "@/lib/people";
import { today } from "@/lib/time";
import { closeFollowUp, saveFollowUpRule } from "./actions";

export const metadata: Metadata = { title: "Follow-ups" };
const SIZE = 50;

export default async function Opportunities({ searchParams }: { searchParams: Promise<{ kind?: string; done?: string; page?: string }> }) {
  const s = await requireRole("owner", "staff"), sp = await searchParams, page = pageOf(sp.page), sb = await createClient(), year = today().slice(0, 4);
  let q = sb.from("follow_ups").select("*, tasks(id, assigned_to, due_on, status, work_state)", { count: "exact" }).order("since", { ascending: !sp.done }).order("id").range((page - 1) * SIZE, page * SIZE - 1);
  q = sp.done ? q.neq("status", "open") : q.eq("status", "open");
  if (sp.kind) q = q.eq("kind", sp.kind);
  const [{ data, count }, { data: sums }, { data: rules }, { data: cohort }, people] = await Promise.all([q, sb.rpc("opportunity_summary"), sb.from("follow_up_rules").select("*").order("label"), sb.rpc("conversion_cohort", { p_from: `${year}-01-01`, p_to: today() }), team()]);
  const S = (sums ?? []) as { kind: string; label: string; issues: number; projected: number | null; without_estimate: number; confirmed: number | null }[], c = (cohort as { submitted: number; approved: number; live: number; first_residual: number; submitted_to_live: number | null; approved_to_live: number | null; median_days_to_decision: number | null; median_days_to_live: number | null }[] | null)?.[0];
  const total = (k: "projected" | "confirmed") => S.reduce((a, r) => a + Number(r[k] ?? 0), 0), missing = S.reduce((a, r) => a + Number(r.without_estimate), 0);
  return (
    <>
      <PageHeader title="Lost revenue and follow-ups" description="One line per problem, with one task. It clears by itself when the cause is fixed. Projected amounts are estimates and are never added to confirmed gaps or to the books." />
      <div className="grid grid-cols-2 gap-4 lg:grid-cols-4">
        <Stat accent label="Open follow-ups" value={S.reduce((a, r) => a + Number(r.issues), 0)} hint={`${S.length} kind(s)`} />
        <Stat label="Projected, a month" value={money(total("projected"))} hint={missing ? `${missing} without an estimate` : "Every one has an estimate"} />
        <Stat label="Confirmed gaps" value={money(total("confirmed"))} hint="From statements and deposits" />
        <Stat label={`Submitted in ${year} and live`} value={c?.submitted_to_live != null ? `${c.submitted_to_live}%` : "—"} hint={c ? `${c.live} of ${c.submitted} submitted, ${c.approved} approved` : ""} />
      </div>
      {c && <p className="mt-2 text-xs text-slate-500">Median days to a decision: {c.median_days_to_decision ?? "not enough data"}. Median days to live: {c.median_days_to_live ?? "not enough data"}. Reached a first residual: {c.first_residual}.</p>}
      <div className="my-6 flex flex-wrap gap-2">{[["", "All", S.reduce((a, r) => a + Number(r.issues), 0)] as const, ...S.map((r) => [r.kind, r.label, r.issues] as const)].map(([k, l, n]) => <Link key={k} href={`/opportunities${k ? `?kind=${k}` : ""}`} className={cx("rounded-lg border px-3 py-1.5 text-sm", (sp.kind ?? "") === k && !sp.done ? "border-slate-900 bg-slate-900 text-white" : "border-slate-200 bg-white hover:bg-slate-50")}>{l} ({n})</Link>)}<Link href="/opportunities?done=1" className={cx("rounded-lg border px-3 py-1.5 text-sm", sp.done ? "border-slate-900 bg-slate-900 text-white" : "border-slate-200 bg-white hover:bg-slate-50")}>Closed</Link></div>
      <Card padded={false}><DataTable head={["Follow-up", "Since", "Who", ">Projected a month", ">Confirmed gap", ""]} empty="Nothing here" rowKeys={(data ?? []).map((f) => f.id)} rows={(data ?? []).map((f) => { const t = f.tasks as unknown as { id: string; assigned_to: string | null; due_on: string | null; status: string; work_state: string | null } | null; return [
        <div key="f">{f.href ? <TextLink href={f.href}>{f.title}</TextLink> : <span className="font-medium">{f.title}</span>}<Muted>{f.detail}{f.period ? ` ${periodLabel(f.period)}` : ""}</Muted>{f.private && <Badge tone="violet">private</Badge>}</div>, dateOnly(f.since), t ? <div key="t"><TextLink href={`/tasks/${t.id}`}>{t.assigned_to ? people.name(t.assigned_to) : "No one"}</TextLink><Muted>{t.due_on ? `due ${dateOnly(t.due_on)}` : ""}</Muted></div> : "—",
        f.projected_monthly == null ? <span key="p" className="text-slate-500">unknown</span> : money(f.projected_monthly), f.confirmed_gap == null ? "—" : money(f.confirmed_gap),
        f.status !== "open" ? <div key="o" className="text-xs"><Badge tone={f.status === "resolved" ? "green" : "gray"}>{f.status}</Badge> {f.outcome}{f.recovered_amount != null && <Muted>Recovered {money(f.recovered_amount)}</Muted>}</div>
          : s.isOwner ? <details key="o"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Close</summary><ActionForm action={closeFollowUp.bind(null, f.id)} submit="Close" variant="secondary" className="mt-2"><input name="outcome" required minLength={3} placeholder="Outcome" aria-label="Outcome" className={input} /><input name="recovered" inputMode="decimal" placeholder="Recovered amount" aria-label="Recovered amount" className={input} /></ActionForm></details> : null]; })} />
        <Pager path="/opportunities" query={sp} page={page} size={SIZE} total={count ?? 0} /></Card>
      {s.isOwner && <Card title="When a follow-up starts" description="Each kind can be off, wait longer, or go to someone else." className="mt-6"><div className="divide-y divide-slate-100">{(rules ?? []).map((r) => <ActionForm key={r.kind} action={saveFollowUpRule.bind(null, r.kind)} inline variant="ghost" resetOnOk={false} className="py-2">
        <div className="w-56 text-sm"><Check name="enabled" defaultChecked={r.enabled}>{r.label}</Check></div><Field label="After days" type="number" min={0} max={365} name="after_days" defaultValue={r.after_days} className="w-24" /><Field label="Task due in" type="number" min={0} max={90} name="due_days" defaultValue={r.due_days} className="w-24" /><Field label="Goes to"><Select name="owner_id" empty="Person on the record" options={people.options} defaultValue={r.owner_id} className="w-48" /></Field><Field label="Backup"><Select name="backup_id" empty="Default" options={people.options} defaultValue={r.backup_id} className="w-44" /></Field></ActionForm>)}</div></Card>}
    </>
  );
}
