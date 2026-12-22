import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, Stat, TextLink, button, input } from "@/components/ui";
import { dateOnly } from "@/lib/format";
import { processorOptions, team } from "@/lib/people";
import { today } from "@/lib/time";
import { addAbsence, addContact, handOver, recordRehearsal, removeContact } from "./actions";

export const metadata: Metadata = { title: "Continuity" };
type Impact = { merchant_id: string; mid: string; dba_name: string; assignee: string | null; alternate: string | null; open_cases: number; fallback: string | null };

export default async function Continuity({ searchParams }: { searchParams: Promise<{ processor?: string; absent?: string }> }) {
  const s = await requireRole("owner", "staff");
  const sp = await searchParams, sb = await createClient();
  const uuid = (v?: string) => (/^[0-9a-f-]{36}$/i.test(v ?? "") ? v! : null), proc = uuid(sp.processor), absent = uuid(sp.absent);
  const [{ data: contacts }, { data: away }, { data: reh }, people, procs, impact] = await Promise.all([
    sb.from("continuity_contacts").select("*").order("area"), sb.from("staff_absences").select("*").gte("ends_on", today()).order("starts_on"), sb.from("rehearsals").select("*").order("performed_at", { ascending: false }).limit(24), team(), processorOptions(),
    proc || absent ? sb.rpc("continuity_impact", { p_processor_id: proc, p_absent: absent }) : null]);
  const rows = (impact?.data ?? []) as Impact[];
  return (
    <>
      <PageHeader title="Continuity" description="Who steps in, what is affected when a person or a processor feed is missing, and proof that the plan was tried." />
      <Card title="What if" description="Take a processor feed or a person away and see who is affected. Nothing is changed or rerouted.">
        <form className="flex flex-wrap items-end gap-3"><Field label="Processor feed is down"><Select name="processor" options={procs} empty="None" defaultValue={proc ?? ""} /></Field><Field label="Person is away"><Select name="absent" options={people.options} empty="Nobody" defaultValue={absent ?? ""} /></Field><button className={button("primary")}>Show the effect</button></form>
        {(proc || absent) && <div className="mt-5 space-y-4">{impact?.error && <Alert tone="red">{impact.error.message}</Alert>}
          <div className="grid gap-4 sm:grid-cols-3"><Stat label="Accounts affected" value={rows.length} /><Stat label="Need someone else" value={rows.filter((r) => r.alternate).length} /><Stat label="Open cases" value={rows.reduce((a, r) => a + Number(r.open_cases), 0)} /></div>
          <DataTable head={["Account", "Looked after by", "Steps in", ">Open cases", "By hand"]} empty="No active accounts are affected" rows={rows.slice(0, 200).map((r) => [<><TextLink href={`/merchants/${r.merchant_id}`}>{r.dba_name}</TextLink><Muted>{r.mid}</Muted></>, r.assignee ?? "Nobody", r.alternate ? <b key="a">{r.alternate}</b> : "No change", r.open_cases, r.fallback ?? "Import the monthly file by hand"])} />{rows.length > 200 && <Muted>Showing 200 of {rows.length}.</Muted>}</div>}</Card>
      <div className="mt-6 grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          <Card title="Who to call" padded={false}><DataTable head={["Area", "First", "Standby", "How to reach", ...(s.isOwner ? [""] : [])]} empty="Add the first contact" rows={(contacts ?? []).map((c) => [<>{c.area}{c.instructions && <Muted>{c.instructions}</Muted>}</>, c.primary_name, c.standby_name, c.how_to_reach, ...(s.isOwner ? [<form key="r" action={removeContact.bind(null, c.id)}><button className={button("ghost", "px-2 py-1 text-xs")}>Remove</button></form>] : [])])} /></Card>
          <Card title="Absences" padded={false}><DataTable head={["Away", "Cover", "Dates", "Work"]} empty="Nobody is planned to be away" rows={(away ?? []).map((a) => [people.name(a.profile_id), people.name(a.backup_to), `${dateOnly(a.starts_on)} – ${dateOnly(a.ends_on)}`, a.applied_at ? <Badge key="b" tone="green">moved</Badge> : <Badge key="b">moves on the day</Badge>])} /></Card>
          <Card title="Rehearsals" padded={false}><DataTable head={["Date", "What", "Result", ">Minutes"]} empty="None recorded yet" rows={(reh ?? []).map((r) => [dateOnly(r.performed_at), <>{r.kind === "restore" ? "Restore a backup" : "Continuity"}{r.backup_ref && <Muted>{r.backup_ref}</Muted>}</>, <><Badge tone={r.passed ? "green" : "red"}>{r.passed ? "passed" : "failed"}</Badge><Muted>{r.result}</Muted>{!!r.checklist?.length && <Muted>{r.checklist.length} step(s) done</Muted>}</>, r.minutes ?? "—"])} /></Card>
        </div>
        {s.isOwner && <div className="space-y-6">
          <Card title="Plan an absence"><ActionForm action={addAbsence} submit="Save"><Field label="Away"><Select name="profile_id" options={people.options} required empty="Choose…" /></Field><Field label="Cover"><Select name="backup_to" options={people.options} required empty="Choose…" /></Field><div className="grid grid-cols-2 gap-2"><Field label="First day" type="date" name="starts_on" required /><Field label="Last day" type="date" name="ends_on" required /></div><Field label="Note" name="note" /></ActionForm></Card>
          <Card title="Hand over now" description="Moves every open case, task and account from one person to another."><ActionForm action={handOver} submit="Move the work" variant="secondary" confirm="Move all open work to the other person now?"><Field label="From"><Select name="from" options={people.options} required empty="Choose…" /></Field><Field label="To"><Select name="to" options={people.options} required empty="Choose…" /></Field><Field label="Reason" name="reason" required minLength={3} /></ActionForm></Card>
          <Card title="Record a rehearsal"><ActionForm action={recordRehearsal} submit="Record" variant="secondary"><Field label="What was tried"><Select name="kind" options={[["restore", "Restore a backup"], ["continuity", "Continuity: a person or feed missing"]]} /></Field><Field label="Backup used" name="backup_ref" placeholder="File name, for a restore" /><Field label="Minutes" type="number" min={1} name="minutes" required />
            <div className="space-y-1.5 text-sm">{["Backup opened with the stored key", "Row counts and fingerprints matched", "Login and two-factor worked", "Standby person was reached", "Manual import was done"].map((x) => <label key={x} className="flex items-center gap-2"><input type="checkbox" name="step" value={x} />{x}</label>)}</div>
            <Field label="Outcome"><Select name="passed" options={[["yes", "Passed"], ["no", "Failed"]]} /></Field><Field label="What happened"><textarea name="result" rows={2} required minLength={5} className={input} /></Field></ActionForm></Card>
          <Card title="Add a contact"><ActionForm action={addContact} submit="Add" variant="secondary"><Field label="Area" name="area" required placeholder="Imports, payouts, hosting…" /><Field label="First" name="primary_name" required /><Field label="Standby" name="standby_name" required /><Field label="How to reach" name="how_to_reach" required /><Field label="Instructions"><textarea name="instructions" rows={2} className={input} /></Field></ActionForm></Card>
        </div>}
      </div>
    </>
  );
}
