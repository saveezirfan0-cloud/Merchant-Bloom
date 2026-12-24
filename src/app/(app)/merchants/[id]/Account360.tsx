import { ActionForm } from "@/components/ActionForm";
import { Field, Muted, Select } from "@/components/fields";
import { People } from "@/components/People";
import { Badge, Card, TextLink } from "@/components/ui";
import { dateOnly, dateTime, words } from "@/lib/format";
import { can } from "@/lib/links";
import { deviceTone, dsTone } from "@/lib/lists";
import { team } from "@/lib/people";
import { createClient } from "@/lib/supabase/server";
import { today } from "@/lib/time";
import { moveDevice } from "../../equipment/actions";
import { recordMilestone, replaceMid, setAccountState } from "../actions";
import { placeDevice } from "./records-actions";
import { createTask } from "../../tasks/actions";

const STATE = { live: ["Live", "green"], unverified: ["Active, first activity not confirmed", "amber"], approved_not_live: ["Approved, not live", "blue"], suspended: ["Suspended", "amber"], closed: ["Closed", "red"], merged: ["Merged", "gray"] } as const;
const MILES = [["first_transaction", "First transaction"], ["first_settlement", "First settlement"], ["first_residual", "First residual"]] as const;
type M = { id: string; mid: string; status: string; merged_into: string | null; closed_on: string | null; suspended_on: string | null; live_since: string | null; replaces_id?: string | null; legal_entity_id: string | null; site_id: string | null; product?: string | null; program_id?: string | null };
const state = (m: M): keyof typeof STATE => (m.merged_into ? "merged" : m.closed_on || m.status === "closed" ? "closed" : m.suspended_on || m.status === "inactive" ? "suspended" : m.live_since ? "live" : m.status === "active" ? "unverified" : "approved_not_live");

/** The rest of what the company knows about one MID, for staff only. */
export async function Account360({ merchant, isOwner, part }: { merchant: M; isOwner: boolean; part: "side" | "main" }) {
  const sb = await createClient(), id = merchant.id, [edit, equip] = await Promise.all([can("merchants", "edit").then((x) => x[0]), can("equipment", "edit").then((x) => x[0])]);
  if (part === "side") {
    const [{ data: events }, { data: miles }, { data: entity }, { data: siblings }, { data: devices }, people] = await Promise.all([sb.from("account_events").select("*").eq("merchant_id", id).order("id", { ascending: false }).limit(20), sb.from("account_milestones").select("*").eq("merchant_id", id),
      merchant.legal_entity_id ? sb.from("legal_entities").select("id, legal_name").eq("id", merchant.legal_entity_id).maybeSingle() : Promise.resolve({ data: null }), merchant.legal_entity_id ? sb.from("merchants").select("id, dba_name, mid").eq("legal_entity_id", merchant.legal_entity_id).neq("id", id).is("merged_into", null).limit(20) : Promise.resolve({ data: [] }), sb.from("terminals").select("id, serial, model, status").eq("merchant_id", id).order("serial"), team()]);
    const { data: feeds } = await sb.rpc("connection_health"), feed = ((feeds ?? []) as { program_id: string; stale: boolean; last_good_at: string | null }[]).find((f) => f.program_id === merchant.program_id);
    const { data: numbers } = await sb.from("merchants").select("id, mid, replaces_id").or(`replaces_id.eq.${id}${merchant.replaces_id ? `,id.eq.${merchant.replaces_id}` : ""}`);
    const next = numbers?.find((x) => x.replaces_id === id), before = numbers?.find((x) => x.id === merchant.replaces_id);
    const st = state(merchant), closed = st === "closed", moves = [...(st === "live" || st === "unverified" || st === "approved_not_live" ? ["suspended"] : []), ...(closed || st === "merged" ? [] : ["closed"]), ...(isOwner && (closed || st === "suspended") ? ["reopened"] : [])];
    return (
      <>
        <Card title="Account"><p className="text-sm"><Badge tone={STATE[st][1]}>{STATE[st][0]}</Badge>{merchant.live_since && ` since ${dateOnly(merchant.live_since)}`}{merchant.closed_on && ` on ${dateOnly(merchant.closed_on)}`}</p>
          {feed?.stale && <p className="mt-2 text-sm"><Badge tone="amber">Statement late</Badge> <span className="text-slate-600">Figures may be out of date. Last good file: {feed.last_good_at ? dateOnly(feed.last_good_at) : "none yet"}.</span></p>}
          {next && <p className="mt-2 text-sm"><span className="text-slate-500">Replaced by </span><TextLink href={`/merchants/${next.id}`}>{next.mid}</TextLink></p>}
          {before && <p className="mt-2 text-sm"><span className="text-slate-500">Replaces </span><TextLink href={`/merchants/${before.id}`}>{before.mid}</TextLink><Muted>Earlier months, cases, tasks and devices are on the old number.</Muted></p>}
          {entity && <p className="mt-2 text-sm"><span className="text-slate-500">Company </span><TextLink href={`/companies/entity/${entity.id}`}>{entity.legal_name}</TextLink></p>}
          {!!siblings?.length && <div className="mt-2 text-sm"><span className="text-slate-500">Its other accounts</span><ul>{siblings.map((x) => <li key={x.id}><TextLink href={`/merchants/${x.id}`}>{x.dba_name}</TextLink> <span className="text-xs text-slate-500">{x.mid}</span></li>)}</ul></div>}
          <dl className="mt-3 space-y-1 text-sm">{MILES.map(([k, l]) => { const x = miles?.find((y) => y.kind === k); return <div key={k} className="flex justify-between gap-3"><dt className="text-slate-500">{l}</dt><dd className="text-right">{x ? <>{dateOnly(x.happened_on)}<Muted>{x.source}</Muted></> : "not confirmed"}</dd></div>; })}</dl>
          {edit && (miles?.length ?? 0) < 3 && !closed && <details className="mt-3"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Record activity</summary><ActionForm action={recordMilestone.bind(null, id)} submit="Record" variant="secondary" className="mt-2"><div className="grid grid-cols-2 gap-2"><Field label="What"><Select name="kind" options={MILES.filter(([k]) => !miles?.some((x) => x.kind === k))} /></Field><Field label="Date" type="date" name="on" required max={today()} /></div><Field label="Where you saw it" name="source" required minLength={3} placeholder="Processor portal, batch report" /></ActionForm></details>}
          {edit && !!moves.length && <details className="mt-2"><summary className="cursor-pointer text-xs font-medium text-slate-600">{moves.length === 1 && moves[0] === "reopened" ? "Reopen" : "Suspend, close or reopen"}</summary><ActionForm action={setAccountState.bind(null, id)} submit="Record" variant="secondary" className="mt-2"><div className="grid grid-cols-2 gap-2"><Field label="Change"><Select name="event" options={moves} /></Field><Field label="Date" type="date" name="on" required max={today()} defaultValue={today()} /></div><Field label="Reason" name="reason" required minLength={3} /></ActionForm></details>}
          {isOwner && !next && st !== "merged" && <details className="mt-2"><summary className="cursor-pointer text-xs font-medium text-slate-600">Replace the number</summary><ActionForm action={replaceMid.bind(null, id)} submit="Replace" variant="secondary" className="mt-2"><p className="mb-2 text-xs text-slate-600">Closes this number and opens the new one with the same partner, terms and contacts. Earlier months stay as they are.</p><div className="grid grid-cols-2 gap-2"><Field label="New number (MID)" name="mid" required /><Field label="From" type="date" name="on" defaultValue={today()} /></div><Field label="Reason" name="reason" required /></ActionForm></details>}
          {!!events?.length && <details className="mt-2"><summary className="cursor-pointer text-xs font-medium text-slate-600">History ({events.length})</summary><ul className="mt-2 space-y-1 text-sm">{events.map((e) => <li key={e.id}>{words(e.event)}, {dateOnly(e.happened_on)}<Muted>{e.reason}. {people.name(e.actor)}, {dateTime(e.created_at)}</Muted></li>)}</ul></details>}</Card>
        <People kind="merchant" id={id} />
        <Card title="Devices"><ul className="space-y-2 text-sm">{(devices ?? []).map((t) => <li key={t.id} className="flex items-center justify-between gap-2"><span><TextLink href={`/equipment/${t.id}`}>{t.serial}</TextLink> <span className="text-slate-500">{t.model}</span></span><span className="flex items-center gap-2"><Badge tone={deviceTone(t.status)}>{t.status}</Badge>{equip && t.status === "replaced" && <ActionForm action={moveDevice.bind(null, t.id)} submit="Came back" variant="ghost" inline><input type="hidden" name="to" value="returned" /><input type="hidden" name="on" value={today()} /></ActionForm>}</span></li>)}{!devices?.length && <li className="text-slate-500">None recorded.</li>}</ul>
          {equip && !closed && <details className="mt-3"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Install or ship a device</summary><ActionForm action={placeDevice.bind(null, id)} submit="Record" variant="secondary" className="mt-2"><div className="grid grid-cols-2 gap-2"><Field label="Serial number" name="serial" required /><Field label="Model, if new" name="model" /><Field label="Now"><Select name="to" options={["installed", "shipped"]} /></Field><Field label="Date" type="date" name="on" required max={today()} defaultValue={today()} /></div></ActionForm></details>}</Card>
      </>
    );
  }
  const [{ data: apps }, { data: cases }, { data: banks }, { data: packs }] = await Promise.all([sb.from("applications").select("id, ref, status, status_on").eq("merchant_id", id).order("created_at", { ascending: false }).limit(10), sb.from("cases").select("id, ref, subject, status, due_at").eq("merchant_id", id).order("created_at", { ascending: false }).limit(10), sb.from("bank_references").select("id, purpose, bank_name, last4, status, effective_on").eq("merchant_id", id).in("status", ["pending", "verified"]), sb.from("ds_envelopes").select("id, title, status").eq("link_kind", "merchant").eq("link_id", id).order("created_at", { ascending: false }).limit(10)]);
  const [{ data: tasks }, people] = await Promise.all([sb.from("tasks").select("id, title, status, due_on, assigned_to").eq("merchant_id", id).order("status", { ascending: false }).order("due_on", { nullsFirst: false }).limit(10), team()]);
  const list = "space-y-2 text-sm", none = <p className="text-sm text-slate-500">None</p>;
  return (
    <div className="grid gap-6 sm:grid-cols-2">
      <Card title="Tasks" description="A follow-up with a date also shows in My day and in the calendar feed.">{tasks?.length ? <ul className={list}>{tasks.map((t) => <li key={t.id}><TextLink href={`/tasks/${t.id}`}>{t.title}</TextLink> {t.status !== "open" && <Badge>{t.status}</Badge>}<Muted>{people.name(t.assigned_to)}{t.due_on ? `, due ${dateOnly(t.due_on)}` : ""}</Muted></li>)}</ul> : none}
        <details className="mt-3"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Add a follow-up</summary><ActionForm action={createTask} submit="Add" variant="secondary" className="mt-2"><input type="hidden" name="merchant_id" value={id} /><Field label="What" name="title" required /><div className="grid grid-cols-2 gap-2"><Field label="Due" type="date" name="due_on" /><Field label="Or exactly (Eastern)" type="datetime-local" name="due_at" /></div><Field label="For"><Select name="assigned_to" empty="Me" options={people.options} /></Field></ActionForm></details></Card>
      <Card title="Cases" action={<TextLink href={`/cases?merchant=${id}`}>All</TextLink>}>{cases?.length ? <ul className={list}>{cases.map((c) => <li key={c.id}><TextLink href={`/cases/${c.id}`}>{c.subject}</TextLink> <Badge>{words(c.status)}</Badge><Muted>{c.ref}</Muted></li>)}</ul> : none}</Card>
      <Card title="Bank accounts" action={<TextLink href={`/bank-register?merchant=${id}`}>Register</TextLink>}>{banks?.length ? <ul className={list}>{banks.map((b) => <li key={b.id}>{b.bank_name} ••{b.last4} <Badge tone={b.status === "verified" ? "green" : "amber"}>{b.status}</Badge><Muted>{b.purpose === "settlement" ? "Settlement" : "Fee debits"}, from {dateOnly(b.effective_on)}</Muted></li>)}</ul> : none}</Card>
      <Card title="Applications">{apps?.length ? <ul className={list}>{apps.map((a) => <li key={a.id}><TextLink href={`/applications/${a.id}`}>{a.ref}</TextLink> <Badge>{words(a.status)}</Badge><Muted>{dateOnly(a.status_on)}</Muted></li>)}</ul> : none}</Card>
      <Card title="Agreements to sign" action={<TextLink href={`/signing/docusign/new?link=merchant:${id}`}>Prepare</TextLink>}>{packs?.length ? <ul className={list}>{packs.map((e) => <li key={e.id}><TextLink href={`/signing/docusign/${e.id}`}>{e.title}</TextLink> <Badge tone={dsTone(e.status)}>{words(e.status)}</Badge></li>)}</ul> : none}</Card>
    </div>
  );
}
