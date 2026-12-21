import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Badge, Card, PageHeader, TextLink, cx, input } from "@/components/ui";
import { dateTime, words } from "@/lib/format";
import { accountOptions, team } from "@/lib/people";
import { createCase } from "./actions";

export const metadata: Metadata = { title: "Cases" };
const KINDS = ["support", "dispute", "equipment", "feed", "reconciliation", "question"];
const VIEWS = [["open", "Open"], ["mine", "Mine"], ["late", "Past deadline"], ["identity", "Identity check"], ["done", "Resolved"]] as const;
const caseTone = (s: string) => (s === "open" ? "blue" : s === "waiting" ? "amber" : "green");

export default async function Cases({ searchParams }: { searchParams: Promise<{ view?: string; kind?: string }> }) {
  const s = await requireRole("owner", "staff");
  const sp = await searchParams; const view = sp.view ?? "open";
  const sb = await createClient();
  let q = sb.from("cases").select("id, ref, kind, subject, status, priority, assigned_to, backup_to, due_at, identity_status, private, merchants(dba_name, mid)").limit(300);
  q = view === "done" ? q.in("status", ["resolved", "closed"]).order("resolved_at", { ascending: false }) : q.in("status", ["open", "waiting"]).order("due_at");
  if (view === "mine") q = q.or(`assigned_to.eq.${s.userId},backup_to.eq.${s.userId}`);
  if (view === "late") q = q.lt("due_at", new Date().toISOString());
  if (view === "identity") q = q.eq("identity_status", "unconfirmed");
  if (sp.kind && KINDS.includes(sp.kind)) q = q.eq("kind", sp.kind);
  const [{ data }, people, accounts] = await Promise.all([q, team(), accountOptions()]);
  const now = new Date();
  return (
    <>
      <PageHeader title="Cases" description="Support, disputes and equipment, each with an owner, a backup and a deadline." />
      <div className="mb-4 flex flex-wrap gap-1">{VIEWS.map(([v, l]) => <Link key={v} href={`/cases?view=${v}`} className={cx("rounded-lg px-3 py-1.5 text-sm", v === view ? "bg-slate-900 text-white" : "text-slate-600 hover:bg-slate-100")}>{l}</Link>)}</div>
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className="lg:col-span-2"><DataTable head={["Case", "Owner", "Deadline", "Status"]} empty="No cases in this view" rows={(data ?? []).map((c) => { const m = c.merchants as unknown as { dba_name: string; mid: string } | null; return [
          <><TextLink href={`/cases/${c.id}`}>{c.subject}</TextLink><Muted>{c.ref} · {words(c.kind)}{m && ` · ${m.dba_name} (${m.mid})`}</Muted>{c.private && <Badge tone="violet">Private</Badge>} {c.identity_status === "unconfirmed" && <Badge tone="amber">Identity check</Badge>}</>,
          <>{people.name(c.assigned_to)}{c.backup_to && <Muted>backup {people.name(c.backup_to)}</Muted>}</>,
          <span key="d" className={cx(view !== "done" && new Date(c.due_at) < now && "text-rose-600")}>{dateTime(c.due_at)}</span>,
          <><Badge tone={caseTone(c.status)}>{c.status}</Badge> {["high", "critical"].includes(c.priority) && <Badge tone="red">{c.priority}</Badge>}</>]; })} /></Card>
        <Card title="Open a case"><ActionForm action={createCase} submit="Open case">
          <Field label="Kind"><Select name="kind" options={KINDS} defaultValue="support" /></Field><Field label="Subject" name="subject" required minLength={3} />
          <Field label="Details"><textarea name="description" rows={3} className={input} /></Field><Field label="Account"><Select name="merchant_id" options={accounts} empty="Not known yet" /></Field>
          <div className="grid grid-cols-2 gap-2"><Field label="Owner"><Select name="assigned_to" options={people.options} defaultValue={s.userId} /></Field><Field label="Backup"><Select name="backup_to" options={people.options} empty="Default" /></Field></div>
          <div className="grid grid-cols-2 gap-2"><Field label="Priority"><Select name="priority" options={["low", "normal", "high", "critical"]} defaultValue="normal" /></Field><Field label="Deadline (ET)" type="datetime-local" name="due_at" /></div>
          <details className="text-sm"><summary className="cursor-pointer text-slate-600">Dispute details</summary><div className="mt-2 space-y-2"><Field label="Reference" name="dispute_ref" /><Field label="Reason" name="dispute_reason" /><Field label="Amount" name="dispute_amount" inputMode="decimal" /></div></details>
        </ActionForm></Card>
      </div>
    </>
  );
}
