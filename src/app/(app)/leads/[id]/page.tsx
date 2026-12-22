import { PartyDocs } from "@/components/PartyDocs";
import { People } from "@/components/People";
import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Badge, Card, PageHeader, TextLink, input, label, table } from "@/components/ui";
import { dateOnly, dateTime, stageLabel } from "@/lib/format";
import { OFF_PATH, PIPELINE, stageTone } from "@/lib/leads";
import { addClaim, convertLead, decideClaim, moveStage, updateLead } from "../actions";
import { createTask } from "../../tasks/actions";

export const metadata: Metadata = { title: "Lead" };

export default async function LeadPage({ params }: { params: Promise<{ id: string }> }) {
  const s = await requireRole("owner", "staff");
  const { id } = await params;
  const supabase = await createClient();
  const { data: lead } = await supabase.from("leads").select("*").eq("id", id).maybeSingle();
  if (!lead) notFound();
  const [{ data: events }, { data: claims }, { data: refs }, { data: staff }, { data: procs }, { data: tasks }, { data: apps }, { data: proc }] = await Promise.all([
    supabase.from("lead_stage_events").select("*").eq("lead_id", id).order("id", { ascending: false }),
    supabase.from("referral_claims").select("*").eq("lead_id", id).order("id"),
    supabase.from("referral_partners").select("id, name, code").order("name"),
    supabase.from("profiles").select("id, full_name, email").in("role", ["owner", "staff"]),
    supabase.from("processors").select("id, name").order("name"),
    supabase.from("tasks").select("id, title, due_on, status, assigned_to").eq("lead_id", id).order("due_on"),
    supabase.from("applications").select("id, ref, status").eq("lead_id", id).order("created_at", { ascending: false }),
    lead.processor_id ? supabase.from("processors").select("name").eq("id", lead.processor_id).maybeSingle() : Promise.resolve({ data: null }),
  ]);
  const people = (staff ?? []) as { id: string; full_name: string | null; email: string }[];
  const person = (pid: string | null) => people.find((p) => p.id === pid)?.full_name ?? people.find((p) => p.id === pid)?.email ?? "—";
  const refName = (rid: string | null) => (refs ?? []).find((r) => r.id === rid)?.name ?? "—";
  const pending = (claims ?? []).filter((c) => c.status === "pending");

  return (
    <>
      <PageHeader eyebrow={<TextLink href="/leads">← Leads</TextLink>} title={lead.dba_name}
        description={[lead.legal_name, lead.owner_name && `Owner: ${lead.owner_name}`, proc?.name].filter(Boolean).join(" · ") || undefined}
        actions={<Badge tone={stageTone(lead.stage)}>{stageLabel[lead.stage]} since {dateOnly(lead.stage_changed_at)}</Badge>} />
      <ol className="mb-6 flex flex-wrap gap-1">
        {PIPELINE.map((st, i) => {
          const reached = PIPELINE.indexOf(lead.stage) >= i;
          return <li key={st} className={"rounded px-2 py-1 text-xs " + (st === lead.stage ? "bg-emerald-700 text-white" : reached ? "bg-emerald-50 text-emerald-700" : "bg-slate-100 text-slate-500")}>{stageLabel[st]}</li>;
        })}
      </ol>
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          <Card title="Follow-up">
            <ActionForm action={updateLead.bind(null, id)} resetOnOk={false} className="grid gap-3 sm:grid-cols-2">
              <div><label className="block"><span className={label}>Next action</span><input name="next_action" defaultValue={lead.next_action ?? ""} className={input} /></label></div>
              <div><label className="block"><span className={label}>Deadline</span><input type="date" name="next_action_due" defaultValue={lead.next_action_due ?? ""} className={input} /></label></div>
              <div><label className="block"><span className={label}>Documents due</span><input name="documents_due" defaultValue={lead.documents_due ?? ""} className={input} /></label></div>
              <div><label className="block"><span className={label}>Last contact</span><input type="date" name="last_contact_at" defaultValue={lead.last_contact_at ?? ""} className={input} /></label></div>
              <div><label className="block"><span className={label}>Assigned to</span>
                <select name="assigned_to" defaultValue={lead.assigned_to ?? ""} className={input}><option value="">—</option>{people.map((p) => <option key={p.id} value={p.id}>{p.full_name ?? p.email}</option>)}</select></label></div>
              <div className="sm:col-span-2"><label className="block"><span className={label}>Notes (staff)</span><textarea name="notes" rows={3} defaultValue={lead.notes ?? ""} className={input} /></label></div>
            </ActionForm>
          </Card>
          <Card title="Stage history" description="Who moved it, when and why." padded={false}>
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>When</th><th className={table.th}>Change</th><th className={table.th}>By</th><th className={table.th}>Reason</th></tr></thead>
              <tbody>{(events ?? []).map((e) => (
                <tr key={e.id}><td className={table.td}>{dateTime(e.changed_at)}</td>
                  <td className={table.td}>{e.from_stage ? `${stageLabel[e.from_stage]} → ` : ""}{stageLabel[e.to_stage]}</td>
                  <td className={table.td}>{person(e.changed_by)}</td><td className={table.td + " whitespace-normal"}>{e.reason ?? "—"}</td></tr>))}
              </tbody>
            </table>
          </Card>
          <Card title="Tasks">
            <ul className="mb-3 space-y-1 text-sm">{(tasks ?? []).map((t) => (
              <li key={t.id}><Badge tone={t.status === "done" ? "green" : "gray"}>{t.status}</Badge> {t.title} · {person(t.assigned_to)}{t.due_on && ` · due ${dateOnly(t.due_on)}`}</li>))}
              {!tasks?.length && <li className="text-slate-500">No tasks yet.</li>}
            </ul>
            <ActionForm action={createTask} inline submit="Add task" variant="secondary">
              <input type="hidden" name="lead_id" value={id} />
              <div className="flex-1"><label className="block"><span className={label}>Task</span><input name="title" required className={input} /></label></div>
              <div><label className="block"><span className={label}>Assignee</span><select name="assigned_to" className={input}>{people.map((p) => <option key={p.id} value={p.id}>{p.full_name ?? p.email}</option>)}</select></label></div>
              <div><label className="block"><span className={label}>Due</span><input type="date" name="due_on" className={input} /></label></div>
            </ActionForm>
          </Card>
        </div>
        <div className="space-y-6">
          <Card title="Applications">{apps?.length ? <ul className="space-y-1 text-sm">{apps.map((a) => <li key={a.id}><TextLink href={`/applications/${a.id}`}>{a.ref}</TextLink> <Badge>{a.status.replaceAll("_", " ")}</Badge></li>)}</ul> : <p className="text-sm text-slate-500">None yet. <TextLink href={`/applications?lead=${id}`}>Start one</TextLink> when the lead is ready to apply.</p>}</Card>
          <People kind="lead" id={id} />
          <Card title="Move stage">
            <ActionForm action={moveStage.bind(null, id)} submit="Move">
              <select name="stage" aria-label="New stage" className={input} defaultValue="">
                <option value="" disabled>Choose…</option>
                {[...PIPELINE, ...OFF_PATH].filter((st) => st !== lead.stage).map((st) => <option key={st} value={st}>{stageLabel[st]}</option>)}
              </select>
              <input name="reason" placeholder="Reason (required for hold, decline, withdraw, close)" className={input} />
            </ActionForm>
          </Card>
          <Card title="Referral credit" description={lead.referral_partner_id ? `Credited to ${refName(lead.referral_partner_id)}` : pending.length > 1 ? "Conflicting claims — no credit until the owner decides" : "No credit yet"}>
            <ul className="mb-3 space-y-3 text-sm">
              {(claims ?? []).map((c) => (
                <li key={c.id} className="rounded-lg border border-slate-100 p-2">
                  <div className="flex items-center justify-between"><b>{refName(c.referral_partner_id)}</b><Badge tone={c.status === "accepted" ? "green" : c.status === "rejected" ? "red" : "amber"}>{c.status}</Badge></div>
                  {c.note && <div className="text-xs text-slate-500">{c.note}</div>}
                  {c.decision_note && <div className="text-xs text-slate-500">Decision: {c.decision_note}</div>}
                  {s.isOwner && c.status === "pending" && (
                    <ActionForm action={decideClaim.bind(null, id, c.id)} submit={null} className="mt-2">
                      <input name="note" required minLength={3} placeholder="Reason (kept in the audit log)" className={input} />
                      <div className="flex gap-2">
                        <button name="decision" value="accept" className="rounded-lg bg-emerald-700 px-3 py-1.5 text-xs font-medium text-white">Accept</button>
                        <button name="decision" value="reject" className="rounded-lg px-3 py-1.5 text-xs font-medium text-rose-700 ring-1 ring-rose-200">Reject</button>
                      </div>
                    </ActionForm>
                  )}
                </li>))}
            </ul>
            <ActionForm action={addClaim.bind(null, id)} submit="Record claim" variant="secondary">
              <select name="referral_partner_id" aria-label="Referral partner" className={input} defaultValue=""><option value="" disabled>Referral partner…</option>{(refs ?? []).map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}</select>
              <input name="note" placeholder="Evidence (intro email, signed form…)" className={input} />
            </ActionForm>
          </Card>
          <PartyDocs kind="lead" id={id} />
          <Card title="Account">
            {lead.merchant_id ? <TextLink href={`/merchants/${lead.merchant_id}`}>Open the merchant account →</TextLink> : (
              <ActionForm action={convertLead.bind(null, id)} submit="Create account">
                <p className="text-xs text-slate-500">Once the processor issues a MID. Splits are set by the owner separately.</p>
                <select name="processor" aria-label="Processor" required className={input} defaultValue={proc?.name ?? ""}><option value="" disabled>Processor…</option>{(procs ?? []).map((p) => <option key={p.id} value={p.name}>{p.name}</option>)}</select>
                <input name="mid" required placeholder="MID (kept as text)" className={input} />
                <input name="location" placeholder="Location (optional)" className={input} />
              </ActionForm>
            )}
          </Card>
        </div>
      </div>
    </>
  );
}
