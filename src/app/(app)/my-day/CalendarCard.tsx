import { ActionForm } from "@/components/ActionForm";
import { Muted } from "@/components/fields";
import { Alert, Badge, Card, button } from "@/components/ui";
import { dateTime } from "@/lib/format";
import { createClient } from "@/lib/supabase/server";
import { PROVIDERS, calendarReady } from "@/lib/server/calendar";
import { connectCalendar, disconnectCalendar, syncCalendarNow } from "./calendar-actions";

const NOTES: Record<string, [tone: "green" | "amber", text: string]> = {
  connected: ["green", "Connected. Your meetings and tasks appear within a few minutes."],
  cancelled: ["amber", "Nothing was connected."],
  failed: ["amber", "The calendar could not be connected. Start again, and allow the calendar permission when asked."],
};

/** Two-way sync of the person's own CRM meetings and dated tasks. */
export async function CalendarCard({ note }: { note?: string }) {
  const sb = await createClient(), ready = PROVIDERS.filter(([p]) => calendarReady(p)), told = note ? NOTES[note] : undefined;
  const [{ data: c }, { data: refused }] = await Promise.all([
    sb.from("calendar_connections").select("provider, account_email, status, last_sync_at, last_error").neq("status", "disconnected").maybeSingle(), sb.rpc("calendar_refused")]);
  const name = PROVIDERS.find(([p]) => p === c?.provider)?.[1], on = c?.status === "connected";
  return (
    <Card title="Calendar sync" description="Your CRM meetings and dated tasks in your own calendar, kept up to date both ways.">
      {told && <div className="mb-3"><Alert tone={told[0]}>{told[1]}</Alert></div>}
      {c && <div className="text-sm">
        <Badge tone={on ? "green" : "red"}>{on ? "connected" : "connect again"}</Badge> <span className="font-medium text-slate-900">{name}</span>{c.account_email && <Muted>{c.account_email}</Muted>}
        <Muted>{c.last_sync_at ? `Last synced ${dateTime(c.last_sync_at)}` : "Not synced yet"}</Muted>
        {c.last_error && <p className="mt-1 text-xs text-rose-600">{c.last_error}{on ? " It is tried again by itself." : " Connect again to go on. Nothing in the CRM was changed."}</p>}
        {Number(refused) > 0 && <p className="mt-1 text-xs text-rose-600">{Number(refused)} item(s) were refused by the calendar. They are still in the CRM.</p>}
      </div>}
      {!ready.length && !c ? <p className="text-sm text-slate-500">Not set up yet. The company has to add its Google or Microsoft keys on the server first. The calendar address below works without them.</p> : (
        <div className="mt-3 flex flex-wrap gap-2">
          {!on && ready.length > 0 && <ActionForm action={connectCalendar} submit={null}><div className="flex flex-wrap gap-2">{ready.map(([p, l]) => <button key={p} name="provider" value={p} className={button("secondary")}>Connect {l}</button>)}</div></ActionForm>}
          {on && <ActionForm action={syncCalendarNow} submit="Sync now" variant="secondary" />}
          {c && <ActionForm action={disconnectCalendar} submit="Disconnect" variant="ghost" />}
        </div>)}
      {ready.length > 0 && <div className="mt-3"><Muted>A calendar called &ldquo;Merchant Bloom CRM&rdquo; is added to your account. Your other calendars are not read. Private items show only as &ldquo;Meeting&rdquo; or &ldquo;Task&rdquo;. If you move or delete an entry, the CRM keeps its own time and asks you.</Muted></div>}
    </Card>
  );
}
