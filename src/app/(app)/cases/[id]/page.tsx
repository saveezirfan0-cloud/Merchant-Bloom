import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { CopyButton } from "@/components/CopyButton";
import { Field, Muted, Select } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, TextLink, button, input } from "@/components/ui";
import { dateTime, money, words } from "@/lib/format";
import { isoToLocal } from "@/lib/time";
import { accountOptions, team } from "@/lib/people";
import { lookupReady } from "@/lib/server/lookup";
import type { Fact } from "@/lib/server/ai";
import { CaseSteps } from "./CaseSteps";
import { addNote, confirmIdentity, decideDraft, lookup, makeDraft, updateCase } from "../actions";

export const metadata: Metadata = { title: "Case" };

export default async function CasePage({ params }: { params: Promise<{ id: string }> }) {
  const me = await requireRole("owner", "staff");
  const { id } = await params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) notFound();
  const sb = await createClient();
  const { data: c } = await sb.from("cases").select("*, merchants(id, dba_name, mid, program_id)").eq("id", id).maybeSingle();
  if (!c) notFound();
  const m = c.merchants as { id: string; dba_name: string; mid: string; program_id: string | null } | null;
  const [{ data: events }, { data: mail }, { data: drafts }, { data: facts }, { data: terminals }, { data: lookups }, people, accounts] = await Promise.all([
    sb.from("case_events").select("id, kind, body, actor_id, created_at").eq("case_id", id).order("id", { ascending: false }),
    sb.from("mailbox_messages").select("id, from_email, from_name, subject, body, received_at, match_status").eq("case_id", id).order("received_at"),
    sb.from("ai_drafts").select("*").eq("case_id", id).order("id", { ascending: false }),
    sb.rpc("case_facts", { p_case_id: id }),
    c.merchant_id ? sb.from("terminals").select("id, serial, model").eq("merchant_id", c.merchant_id) : Promise.resolve({ data: [] }),
    sb.from("processor_lookups").select("id, result, as_of").eq("case_id", id).order("id", { ascending: false }).limit(3),
    team(), c.identity_status === "unconfirmed" ? accountOptions() : Promise.resolve([]),
  ]);
  const f = facts as { facts: Fact[]; blocked?: string } | null;
  const isDispute = c.kind === "dispute" || c.dispute_amount !== null;
  const variance = c.dispute_amount !== null && c.settled_amount !== null ? Number(c.dispute_amount) - Number(c.settled_amount) : null;
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/cases">Cases</TextLink>} title={c.subject}
        description={<>{c.ref} · {words(c.kind)} · opened {dateTime(c.created_at)}{m && <> · <TextLink href={`/merchants/${m.id}`}>{m.dba_name} ({m.mid})</TextLink></>}{c.application_id && <> · <TextLink href={`/applications/${c.application_id}`}>application</TextLink></>}</>}
        actions={<><Badge tone={c.status === "open" ? "blue" : c.status === "waiting" ? "amber" : "green"}>{c.status}</Badge>{c.private && <Badge tone="violet">Private</Badge>}</>} />
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          {c.identity_status === "unconfirmed" && (
            <Card title="Who is this?" description="The sender is not verified. No account data is used until someone confirms it.">
              <ActionForm action={confirmIdentity.bind(null, id)} submit="Confirm identity"><Field label="Account"><Select name="merchant_id" options={accounts} empty="Choose…" required /></Field><Field label="How did you confirm it?" name="note" required placeholder="Called the number on file" /></ActionForm>
            </Card>)}
          {(c.description || !!mail?.length) && <Card title="Messages"><div className="space-y-4 text-sm">
            {c.description && <p className="whitespace-pre-wrap text-slate-700">{c.description}</p>}
            {(mail ?? []).map((x) => <div key={x.id} className="rounded-lg border border-slate-200 p-3"><div className="flex flex-wrap justify-between gap-2"><span className="font-medium text-slate-900">{x.from_name || x.from_email}</span><Badge tone={x.match_status === "matched" ? "green" : "amber"}>{x.match_status === "matched" ? "sender verified" : x.match_status}</Badge></div><Muted>{x.from_email} · {dateTime(x.received_at)}</Muted><p className="mt-2 whitespace-pre-wrap break-words text-slate-700">{x.body}</p></div>)}
          </div></Card>}
          <CaseSteps caseId={id} merchantId={c.merchant_id} closed={["resolved", "closed"].includes(c.status)} choice={c.template_choice} isOwner={me.isOwner} />
          <Card title="Reply draft" description="Built from dated records. A person checks and sends it; the CRM never does." action={<ActionForm action={makeDraft.bind(null, id)} submit="Write a draft" variant="secondary" resetOnOk={false} />}>
            {f?.blocked && <Alert tone="amber">{f.blocked}</Alert>}
            {!!f?.facts?.length && <ul className="mb-4 space-y-1 text-sm">{f.facts.map((x, i) => <li key={i}><span className="text-slate-500">{x.label}:</span> <span className="font-medium text-slate-900">{x.value}</span> <span className="text-xs text-slate-500">{x.source}, {dateTime(x.as_of)}</span></li>)}</ul>}
            <div className="space-y-4">{(drafts ?? []).map((d) => d.status === "draft" ? (
              <ActionForm key={d.id} action={decideDraft.bind(null, d.id, id)} submit={null} className="rounded-lg border border-emerald-200 p-3">
                <Muted>{d.provider === "template" ? "Template" : `AI draft (${d.model}), cost $${Number(d.cost_usd).toFixed(4)}`} · {dateTime(d.created_at)}</Muted>
                <textarea name="body" defaultValue={d.body} rows={9} aria-label="Draft" className={input} />
                <div className="flex gap-2"><button name="decision" value="approve" className={button("primary")}>Approve text</button><button name="decision" value="reject" className={button("ghost")}>Reject</button></div>
              </ActionForm>) : (
              <div key={d.id} className="rounded-lg border border-slate-200 p-3 text-sm"><div className="flex items-center justify-between"><span><Badge tone={d.status === "approved" ? "green" : "gray"}>{d.status}</Badge> <span className="text-xs text-slate-500">by {people.name(d.decided_by)}</span></span>{d.status === "approved" && <CopyButton text={d.body} />}</div>{d.status === "approved" && <p className="mt-2 whitespace-pre-wrap text-slate-700">{d.body}</p>}</div>))}</div>
          </Card>
          <Card title="History"><ActionForm action={addNote.bind(null, id)} submit="Add note" variant="secondary"><textarea name="body" rows={2} required aria-label="Note" className={input} placeholder="Add a note" /></ActionForm>
            <ul className="mt-4 space-y-3 text-sm">{(events ?? []).map((e) => <li key={e.id} className="border-l-2 border-slate-200 pl-3"><p className="text-slate-700">{e.body}</p><Muted>{e.actor_id ? people.name(e.actor_id) : "System"} · {dateTime(e.created_at)}</Muted></li>)}</ul></Card>
        </div>
        <div className="space-y-6">
          <Card title="Manage"><ActionForm action={updateCase.bind(null, id)} submit="Save" resetOnOk={false}>
            <div className="grid grid-cols-2 gap-2"><Field label="Status"><Select name="status" options={["open", "waiting", "resolved", "closed"]} defaultValue={c.status} /></Field><Field label="Priority"><Select name="priority" options={["low", "normal", "high", "critical"]} defaultValue={c.priority} /></Field></div>
            <Field label="Owner"><Select name="assigned_to" options={people.options} defaultValue={c.assigned_to} /></Field><Field label="Backup"><Select name="backup_to" options={people.options} empty="None" defaultValue={c.backup_to} /></Field>
            <Field label="Deadline (ET)" type="datetime-local" name="due_at" defaultValue={isoToLocal(c.due_at)} />
            {!!terminals?.length && <Field label="Terminal"><Select name="terminal_id" empty="None" defaultValue={c.terminal_id} options={(terminals as { id: string; serial: string; model: string | null }[]).map((t) => [t.id, `${t.model ?? "Terminal"} ${t.serial}`] as const)} /></Field>}
            {isDispute && <fieldset className="space-y-2 rounded-lg border border-slate-200 p-3"><legend className="px-1 text-xs font-medium text-slate-500">Dispute</legend>
              <Field label="Reference" name="dispute_ref" defaultValue={c.dispute_ref ?? ""} /><Field label="Reason" name="dispute_reason" defaultValue={c.dispute_reason ?? ""} />
              <div className="grid grid-cols-2 gap-2"><Field label="Reported" name="dispute_amount" defaultValue={c.dispute_amount ?? ""} inputMode="decimal" /><Field label="Settled" name="settled_amount" defaultValue={c.settled_amount ?? ""} inputMode="decimal" /></div>
              <Field label="Outcome"><Select name="dispute_outcome" options={["pending", "won", "lost", "accepted"]} empty="—" defaultValue={c.dispute_outcome} /></Field>
              {variance !== null && variance !== 0 && <p className="text-sm text-amber-700">{money(variance)} variance, cause not verified.</p>}</fieldset>}
            <Field label="Resolution"><textarea name="resolution" rows={2} defaultValue={c.resolution ?? ""} className={input} /></Field>
          </ActionForm></Card>
          {m?.program_id && lookupReady(m.program_id) && <Card title="Processor lookup" description="Read-only."><ActionForm action={lookup.bind(null, id, m.program_id)} submit="Read status" variant="secondary" />{(lookups ?? []).map((l) => <div key={l.id} className="mt-3 text-sm"><Muted>As of {dateTime(l.as_of)}</Muted>{Object.entries(l.result as Record<string, unknown>).map(([k, v]) => <div key={k} className="flex justify-between gap-2"><span className="text-slate-500">{words(k)}</span><span className="font-medium">{String(v)}</span></div>)}</div>)}</Card>}
        </div>
      </div>
    </>
  );
}
