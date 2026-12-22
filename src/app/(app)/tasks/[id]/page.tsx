import type { Metadata } from "next";
import { refuse, requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Field, Muted, Select } from "@/components/fields";
import { Badge, Card, PageHeader, TextLink, button, input } from "@/components/ui";
import { dateOnly, dateTime, words } from "@/lib/format";
import { team } from "@/lib/people";
import { isoToLocal } from "@/lib/time";
import { PriorityBadge, TaskFields } from "../TaskFields";
import { changeTask, decideRequest, decideTask, requestChange, setTaskStatus, taskStep } from "../actions";

export const metadata: Metadata = { title: "Task" };

export default async function TaskPage({ params }: { params: Promise<{ id: string }> }) {
  const s = await requireRole("owner", "staff");
  const { id } = await params, sb = await createClient();
  const { data: t } = /^[0-9a-f-]{36}$/.test(id) ? await sb.from("tasks").select("*").eq("id", id).maybeSingle() : { data: null };
  if (!t) return refuse();
  const [{ data: events }, { data: reqs }, people] = await Promise.all([sb.from("task_events").select("id, event, note, actor, created_at, route").eq("task_id", id).order("id"), sb.from("task_requests").select("*").eq("task_id", id).order("id", { ascending: false }), team()]);
  const mine = [t.assigned_to, t.backup_to].includes(s.userId), decides = t.protected && ((s.isOwner && t.assigned_by === s.userId) || s.isPrivateOwner), open = t.status === "open", late = open && (t.due_at ? new Date(t.due_at) < new Date() : t.due_on && t.due_on < new Date().toISOString().slice(0, 10));
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/tasks">← Tasks</TextLink>} title={t.title} description={<>{t.sanitized && <Badge tone="violet">{t.neutral_ref}</Badge>} <Badge tone={open ? "blue" : t.status === "done" ? "green" : "gray"}>{t.status}</Badge> {t.protected && <Badge>{words(t.work_state ?? "assigned")}</Badge>} <PriorityBadge value={t.priority} /> {late && <Badge tone="red">overdue</Badge>}</>} />
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          <Card title="What is needed"><p className="whitespace-pre-wrap text-sm">{t.details || "No further details."}</p>
            <dl className="mt-4 grid gap-3 text-sm sm:grid-cols-2">{([["Assigned to", people.name(t.assigned_to)], ["Backup", people.name(t.backup_to)], ["Assigned by", t.assigned_by ? people.name(t.assigned_by) : "—"], ["Deadline", t.due_at ? `${dateTime(t.due_at)} Eastern` : dateOnly(t.due_on)], ...(t.original_due_on && t.original_due_on !== t.due_on ? [["First deadline", dateOnly(t.original_due_on)]] : [])] as [string, string][]).map(([k, v]) => <div key={k}><dt className="text-xs text-slate-500">{k}</dt><dd>{v}</dd></div>)}</dl>
            <div className="mt-3 flex gap-3 text-sm">{t.merchant_id && <TextLink href={`/merchants/${t.merchant_id}`}>Open the account</TextLink>}{t.lead_id && <TextLink href={`/leads/${t.lead_id}`}>Open the lead</TextLink>}</div></Card>
          <Card title="History"><ol className="space-y-3 text-sm">{(events ?? []).map((e) => <li key={e.id}><span className="font-medium">{words(e.event)}</span> <span className="text-xs text-slate-500">{dateTime(e.created_at)}{e.actor ? ` · ${people.name(e.actor)}` : ""}{e.route ? ` · from ${e.route}` : ""}</span>{e.note && <p className="text-slate-600">{e.note}</p>}</li>)}{!events?.length && <li className="text-slate-500">Created {dateTime(t.created_at)}.</li>}</ol></Card>
        </div>
        <div className="space-y-6">
          {open && !t.protected && <Card title="Finish"><div className="flex flex-wrap gap-2"><ActionForm action={setTaskStatus.bind(null, id, "done")} submit="Mark done" /><ActionForm action={setTaskStatus.bind(null, id, "cancelled")} submit={t.recurrence === "none" ? "Cancel" : "Cancel this date"} variant="ghost" /></div></Card>}
          {open && (decides || !t.protected) && <Card title="Change it" description={t.protected ? `${people.name(t.assigned_to)} is told.` : undefined}><ActionForm action={changeTask.bind(null, id)} submit="Save the change" variant="secondary" resetOnOk={false}>
            <Field label="Due" type="date" name="due_on" defaultValue={t.due_at ? "" : t.due_on ?? ""} /><Field label="Or an exact deadline (Eastern)" type="datetime-local" name="due_at" defaultValue={isoToLocal(t.due_at)} /><TaskFields priority={t.priority} remind={t.remind_minutes} recurrence={t.recurrence} /></ActionForm></Card>}
          {open && t.protected && mine && t.work_state !== "submitted" && <Card title="Your work" description="The deadline and the task itself can only be changed by the person who assigned it."><ActionForm action={taskStep.bind(null, id)} submit={null}>
            <Field label="Note"><textarea name="note" rows={3} className={input} placeholder="What was done, or what is in the way" /></Field>
            <div className="flex flex-wrap gap-2">{["assigned", "returned"].includes(t.work_state ?? "") && <button name="step" value="acknowledged" className={button("secondary")}>I have seen this</button>}{t.work_state !== "in_progress" && <button name="step" value="in_progress" className={button("secondary")}>Started</button>}<button name="step" value="submitted" className={button()}>Hand in</button></div></ActionForm></Card>}
          {open && t.protected && mine && t.work_state === "submitted" && <Card title="Waiting for acceptance"><Muted>{people.name(t.assigned_by)} has been told. Your record stays as it is.</Muted></Card>}
          {decides && (t.work_state === "submitted" || !open) && <Card title={open ? "Handed in for your decision" : "Closed"}><ActionForm action={decideTask.bind(null, id)} submit={null}>
            <Field label={open ? "Note (needed to send it back)" : "Why it has to be reopened"}><textarea name="note" rows={2} className={input} /></Field>
            <div className="flex gap-2">{open ? <><button name="decision" value="accept" className={button()}>Accept</button><button name="decision" value="return" className={button("danger")}>Send back</button></> : <button name="decision" value="reopen" className={button("secondary")}>Reopen</button>}</div></ActionForm></Card>}
          {open && t.protected && mine && <Card title="Ask for a change"><ActionForm action={requestChange.bind(null, id)} submit="Ask" variant="secondary"><Field label="Change"><Select name="kind" required options={[["extension", "More time"], ["reassign", "Someone else"], ["cancel", "Cancel it"]]} defaultValue="extension" /></Field><Field label="New deadline (Eastern)" type="datetime-local" name="due" /><Field label="Who instead"><Select name="to" empty="Not needed" options={people.options} /></Field><Field label="Reason" name="reason" required minLength={3} /></ActionForm></Card>}
          {!!reqs?.length && <Card title="Change requests"><ul className="space-y-4 text-sm">{reqs.map((r) => <li key={r.id}><div className="flex items-center gap-2"><Badge tone={r.status === "approved" ? "green" : r.status === "pending" ? "amber" : "gray"}>{r.status}</Badge>{r.kind === "extension" ? `More time, until ${dateTime(r.new_due_at)}` : r.kind === "reassign" ? `Give to ${people.name(r.new_assignee)}` : "Cancel"}</div><Muted>{r.reason} · {people.name(r.requested_by)}{r.decision_note ? ` · ${r.decision_note}` : ""}</Muted>
            {r.status === "pending" && decides && r.requested_by !== s.userId && <ActionForm action={decideRequest.bind(null, r.id, id)} submit={null} className="mt-2"><input name="note" placeholder="Note" aria-label="Note" className={input} /><div className="flex gap-2"><button name="decision" value="approve" className={button()}>Approve</button><button name="decision" value="reject" className={button("danger")}>Refuse</button></div></ActionForm>}</li>)}</ul></Card>}
        </div>
      </div>
    </>
  );
}
