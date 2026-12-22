import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, Field, Muted, Select } from "@/components/fields";
import { Alert, Badge, Card, EmptyState, PageHeader, Stat, TextLink, button, cx, input } from "@/components/ui";
import { dateOnly, dateTime } from "@/lib/format";
import { today } from "@/lib/time";
import { transcribeReady } from "@/lib/server/ai";
import { accountOptions, team } from "@/lib/people";
import { setTaskStatus } from "../tasks/actions";
import { VoiceNote } from "./VoiceNote";
import { confirmVoice, linkCalendar, newFeed, proposeVoice, readAlert, savePrefs, syncCalendar } from "./actions";
import { ZONES, type ProposedTask } from "@/lib/voice";
import { AutoRefresh } from "@/components/AutoRefresh";
import { CalendarCard } from "./CalendarCard";
import { CalendarConflicts } from "./CalendarConflicts";
import { PriorityBadge } from "../tasks/TaskFields";

export const metadata: Metadata = { title: "My day" };
const time = (v: string) => new Date(v).toLocaleTimeString("en-US", { timeStyle: "short", timeZone: "America/New_York" });

type Line = { title: string; detail: string; href: string };
const DIGEST = [["unassigned", "Applications without an owner"], ["overdue", "Overdue"], ["stale", "Processor files that are late"], ["jobs", "Background jobs"], ["changed", "Changed in the last 24 hours"]] as const;

export default async function MyDay({ searchParams }: { searchParams: Promise<{ error?: string; calendar?: string }> }) {
  const { error, calendar } = await searchParams;
  const s = await requireRole("owner", "staff");
  const sb = await createClient();
  const now = new Date();
  const [{ data: alerts }, { data: tasks }, { data: meetings }, { data: cases }, { data: prefs }, { data: notes }, { data: cal }, people, { data: dg }] = await Promise.all([
    sb.from("alerts").select("id, title, detail, severity, href, created_at").is("read_at", null).is("resolved_at", null).order("severity").order("id", { ascending: false }).limit(20),
    sb.from("tasks").select("id, title, due_on, due_at, recurrence, protected, priority").eq("assigned_to", s.userId).eq("status", "open").order("due_on", { nullsFirst: false }).limit(100),
    sb.from("meetings").select("id, title, with_name, location, starts_at, status, outcome").eq("owner_id", s.userId).in("status", ["scheduled", "held"])
      .gte("starts_at", new Date(now.getTime() - 14 * 86_400_000).toISOString()).lte("starts_at", new Date(now.getTime() + 2 * 86_400_000).toISOString()).order("starts_at"),
    sb.from("cases").select("id, ref, subject, due_at, priority").eq("assigned_to", s.userId).in("status", ["open", "waiting"]).order("due_at").limit(20),
    sb.from("reminder_prefs").select("*").maybeSingle(),
    sb.from("voice_notes").select("id, transcript, proposed").eq("status", "proposed").order("id", { ascending: false }).limit(5),
    sb.from("calendar_links").select("import_url, last_sync_at, last_error, feed_hash").maybeSingle(),
    team(), sb.rpc("morning_digest"),
  ]);
  const accounts = notes?.length ? await accountOptions() : [];
  const digest = dg as Record<string, Line[]> | null;
  const t0 = today(), dayOf = (v: string) => new Date(v).toLocaleDateString("sv-SE", { timeZone: "America/New_York" });
  const due = (tasks ?? []).filter((t) => t.due_on && t.due_on <= t0), later = (tasks ?? []).filter((t) => !t.due_on || t.due_on > t0).slice(0, 8);
  const agenda = (meetings ?? []).filter((m) => dayOf(m.starts_at) === t0);
  const unrecorded = (meetings ?? []).filter((m) => new Date(m.starts_at) < now && !m.outcome?.trim());
  const late = (cases ?? []).filter((c) => new Date(c.due_at) < now).length;

  return (
    <>
      <AutoRefresh />
      <PageHeader title={`Good ${now.getUTCHours() < 16 ? "morning" : "afternoon"}, ${(s.profile.full_name ?? "there").split(" ")[0]}`} description={`${dateOnly(t0)}. What needs you today, across meetings, tasks and cases.`} />
      {error === "forbidden" && <div className="mb-6"><Alert tone="amber" title="You do not have access to that page">Ask the owner if you need it. Your permissions are set for each area.</Alert></div>}
      <div className="grid grid-cols-2 gap-4 lg:grid-cols-4">
        <Stat accent label="Tasks due" value={due.length} hint={`${due.filter((t) => t.due_on! < t0).length} overdue`} />
        <Stat label="Meetings today" value={agenda.length} hint={unrecorded.length ? `${unrecorded.length} outcome(s) to record` : "Outcomes up to date"} />
        <Stat label="Open cases" value={cases?.length ?? 0} hint={late ? `${late} past deadline` : "None past deadline"} />
        <Stat label="Alerts" value={alerts?.length ?? 0} hint="Unread" />
      </div>
      <div className="mt-6 grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          {!!alerts?.length && (
            <Card title="Alerts" padded={false}><ul className="divide-y divide-slate-100">{alerts.map((a) => (
              <li key={a.id} className="flex items-start justify-between gap-3 px-5 py-3 text-sm">
                <div><Badge tone={a.severity === "critical" ? "red" : a.severity === "warning" ? "amber" : "blue"}>{a.severity}</Badge> <span className="font-medium text-slate-900">{a.href ? <TextLink href={a.href}>{a.title}</TextLink> : a.title}</span>{a.detail && <Muted>{a.detail}</Muted>}</div>
                <form action={async () => { "use server"; await readAlert(a.id); }}><button className={button("ghost", "px-2 py-1 text-xs")}>Mark read</button></form>
              </li>))}</ul></Card>
          )}
          <CalendarConflicts />
          {digest && <Card title="Morning summary" description={`As of ${dateTime(digest.as_of as unknown as string)}. The same summary is sent by e-mail.`}>{DIGEST.every(([k]) => !digest[k]?.length) ? <p className="text-sm text-slate-500">Nothing is waiting.</p> : <div className="grid gap-5 sm:grid-cols-2">{DIGEST.filter(([k]) => digest[k]?.length).map(([k, l]) => <section key={k}><h3 className="text-xs font-semibold text-slate-600">{l} ({digest[k].length})</h3><ul className="mt-1 space-y-1 text-sm">{digest[k].slice(0, 6).map((x, i) => <li key={i}><TextLink href={x.href}>{x.title}</TextLink><Muted>{x.detail}</Muted></li>)}</ul></section>)}</div>}</Card>}
          <Card title="Today" padded={false}>
            {!agenda.length && !due.length ? <EmptyState title="Nothing due today" /> : (
              <ul className="divide-y divide-slate-100">
                {agenda.map((m) => <li key={m.id} className="flex gap-4 px-5 py-3 text-sm"><span className="w-20 shrink-0 tabular-nums text-slate-500">{time(m.starts_at)}</span><div><TextLink href={`/meetings?id=${m.id}`}>{m.title}</TextLink><Muted>{[m.with_name, m.location].filter(Boolean).join(" · ")}</Muted></div></li>)}
                {due.map((t) => <li key={t.id} className="flex items-center justify-between gap-4 px-5 py-3 text-sm"><div><TextLink href={`/tasks/${t.id}`}>{t.title}</TextLink> <PriorityBadge value={t.priority} /> {t.recurrence !== "none" && <Badge>{t.recurrence}</Badge>}<div className={cx("text-xs", t.due_on! < t0 ? "text-rose-600" : "text-slate-500")}>Due {t.due_at ? dateTime(t.due_at) : dateOnly(t.due_on)}</div></div>{!t.protected ? <ActionForm action={setTaskStatus.bind(null, t.id, "done")} submit="Done" variant="secondary" /> : <TextLink href={`/tasks/${t.id}`}>Open</TextLink>}</li>)}
              </ul>)}
          </Card>
          {!!unrecorded.length && <Card title="Meetings without an outcome" padded={false}><ul className="divide-y divide-slate-100">{unrecorded.map((m) => <li key={m.id} className="px-5 py-3 text-sm"><TextLink href={`/meetings?id=${m.id}`}>{m.title}</TextLink><Muted>{dateTime(m.starts_at)}</Muted></li>)}</ul></Card>}
          <div className="grid gap-6 sm:grid-cols-2">
            <Card title="Your open cases" padded={false}>{!cases?.length ? <EmptyState title="No open cases" /> : <ul className="divide-y divide-slate-100">{cases.map((c) => <li key={c.id} className="px-5 py-3 text-sm"><TextLink href={`/cases/${c.id}`}>{c.subject}</TextLink><div className={cx("text-xs", new Date(c.due_at) < now ? "text-rose-600" : "text-slate-500")}>{c.ref} · due {dateTime(c.due_at)}</div></li>)}</ul>}</Card>
            <Card title="Coming up" padded={false}>{!later.length ? <EmptyState title="Nothing scheduled" /> : <ul className="divide-y divide-slate-100">{later.map((t) => <li key={t.id} className="px-5 py-3 text-sm"><TextLink href={`/tasks/${t.id}`}>{t.title}</TextLink> <PriorityBadge value={t.priority} /><Muted>{t.due_on ? dateOnly(t.due_on) : "No date"}</Muted></li>)}</ul>}</Card>
          </div>
        </div>
        <div className="space-y-6">
          <Card title="Quick note to task" description="Say it in a sentence. You confirm before anything is created.">
            <VoiceNote action={proposeVoice} canRecord={transcribeReady()} />
            {(notes ?? []).map((n) => { const p = n.proposed as ProposedTask, who = p.people ?? [], found = p.accounts ?? [], ask = who.length > 1 || p.unknown; return (
              <div key={n.id} className="mt-4 rounded-lg border border-emerald-200 p-3">
                <Muted>“{n.transcript}”</Muted>
                <ActionForm action={confirmVoice.bind(null, n.id)} submit={null} className="mt-2">
                  <Field label="Task" name="title" defaultValue={p.title} required />
                  <div className="grid grid-cols-2 gap-2"><Field label="Due" type="date" name="due_on" defaultValue={p.due_on ?? ""} /><Field label="Repeats"><Select name="recurrence" options={["none", "daily", "weekly", "monthly"]} defaultValue={p.recurrence} /></Field></div>
                  <div className="grid grid-cols-2 gap-2"><Field label="Hour" type="time" name="due_time" defaultValue={p.due_time ?? ""} /><Field label="Time zone"><Select name="tz" options={ZONES} defaultValue={p.tz ?? ZONES[0][0]} /></Field></div>
                  <Field label="Assignee" hint={who.length > 1 ? "The note fits more than one person. Choose who it is for." : p.unknown ? `Nobody on the team is called ${p.unknown}. Choose who it is for.` : undefined}><Select name="assigned_to" required empty={ask ? "Who?" : undefined} options={who.length > 1 ? people.options.filter(([id]) => who.includes(id)) : people.options} defaultValue={ask ? "" : who[0] ?? s.userId} /></Field>
                  {accounts.length > 0 && <Field label="Account" hint={found.length > 1 ? "The note fits more than one account." : undefined}><Select name="merchant_id" empty="None" options={found.length > 1 ? [["?", "Which one?"], ...accounts.filter(([id]) => found.includes(id))] : accounts} defaultValue={found.length > 1 ? "?" : found[0] ?? ""} /></Field>}
                  <div className="flex gap-2"><button name="decision" value="accept" className={button("primary")}>Create task</button><button name="decision" value="discard" className={button("ghost")} formNoValidate>Discard</button></div>
                </ActionForm>
              </div>); })}
          </Card>
          <Card title="Reminders" description="Sent to your sign-in e-mail.">
            <ActionForm action={savePrefs} submit="Save reminders" variant="secondary" resetOnOk={false}>
              <Check name="morning_agenda" defaultChecked={prefs?.morning_agenda ?? true}>Morning agenda</Check>
              <Check name="end_of_day" defaultChecked={prefs?.end_of_day ?? true}>End-of-day summary</Check>
              <div className="grid grid-cols-3 gap-2">
                <Field label="Morning" type="number" min={0} max={23} name="morning_hour" defaultValue={prefs?.morning_hour ?? 8} />
                <Field label="Evening" type="number" min={0} max={23} name="evening_hour" defaultValue={prefs?.evening_hour ?? 18} />
                <Field label="Days ahead" type="number" min={0} max={14} name="days_ahead" defaultValue={prefs?.days_ahead ?? 1} />
              </div>
              <Field label="Time zone" name="timezone" defaultValue={prefs?.timezone ?? "America/New_York"} />
            </ActionForm>
          </Card>
          <CalendarCard note={calendar} />
          <Card title="Calendar by address" description="Read-only. Google Calendar or Outlook, by private calendar address.">
            <ActionForm action={linkCalendar} submit={cal?.import_url ? "Update" : "Connect"} variant="secondary">
              <Field label="Your calendar's secret iCal address"><input name="import_url" type="password" autoComplete="off" className={input} placeholder={cal?.import_url ? "Connected. Leave blank and save to disconnect" : "https://calendar.google.com/…/basic.ics"} /></Field>
            </ActionForm>
            {cal?.last_error && <p className="mt-2 text-xs text-rose-600">{cal.last_error}</p>}
            {cal?.last_sync_at && <Muted>Last read {dateTime(cal.last_sync_at)}</Muted>}
            <div className="mt-3 flex flex-wrap gap-2">{cal?.import_url && <ActionForm action={syncCalendar} submit="Read now" variant="ghost" />}<ActionForm action={newFeed} submit={cal?.feed_hash ? "Replace my CRM feed address" : "Get a feed of CRM meetings and tasks"} variant="ghost" /></div>
          </Card>
        </div>
      </div>
    </>
  );
}
