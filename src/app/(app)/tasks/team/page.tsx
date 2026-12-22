import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { DataTable, Muted } from "@/components/fields";
import { Alert, Card, PageHeader, Stat, TextLink } from "@/components/ui";

export const metadata: Metadata = { title: "Team workload" };
type W = { profile_id: string | null; person: string; open_tasks: number; overdue: number; due_week: number; oldest_days: number | null; handed_in: number; requests: number; done: number; done_late: number; postponed: number; reassigned: number; cancelled: number; cases: number; cases_late: number; meetings: number };

export default async function TeamWorkload() {
  await requireRole("owner");
  const { data, error } = await (await createClient()).rpc("team_workload");
  const rows = (data ?? []) as W[], sum = (k: keyof W) => rows.reduce((a, r) => a + Number(r[k] ?? 0), 0);
  const list = (r: W, show: string, n: number) => (n ? <TextLink href={`/tasks?person=${r.profile_id ?? "none"}&show=${show}`}>{n}</TextLink> : 0);
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/tasks">← Tasks</TextLink>} title="Team workload" description="Open work for each person now, and what happened in the last 30 days. Every number of tasks opens its list." />
      {error && <Alert tone="red">{error.message}</Alert>}
      <div className="mb-6 grid grid-cols-2 gap-4 lg:grid-cols-4"><Stat label="Open tasks" value={sum("open_tasks")} /><Stat accent label="Overdue" value={sum("overdue")} hint={`Oldest ${Math.max(0, ...rows.map((r) => r.oldest_days ?? 0))} days`} /><Stat label="Waiting for your decision" value={sum("handed_in") + sum("requests")} hint={`${sum("handed_in")} handed in, ${sum("requests")} change requests`} /><Stat label="Done in 30 days" value={sum("done")} hint={`${sum("done_late")} after the first deadline`} /></div>
      <Card padded={false}><DataTable head={["Person", ">Open", ">Overdue", ">Next 7 days", ">To decide", ">Done", ">Moved", "Cases and meetings"]} empty="Nobody has open work"
        rows={rows.map((r) => [<span key="n" className="font-medium text-slate-900">{r.person}</span>, list(r, "open", r.open_tasks), <div key="o">{list(r, "overdue", r.overdue)}{r.oldest_days != null && <Muted>oldest {r.oldest_days} days</Muted>}</div>, r.due_week, r.handed_in + r.requests,
          <div key="d">{list(r, "done", r.done)}<Muted>{r.done_late} late, {r.cancelled} cancelled</Muted></div>, <div key="m">{r.postponed}<Muted>{r.reassigned} taken over</Muted></div>, <div key="c" className="text-xs">{r.cases} open cases{r.cases_late ? `, ${r.cases_late} late` : ""}<Muted>{r.meetings} meetings without an outcome</Muted></div>])}
        foot={["Team", sum("open_tasks"), sum("overdue"), sum("due_week"), sum("handed_in") + sum("requests"), sum("done"), sum("postponed"), ""]} /></Card>
    </>
  );
}
