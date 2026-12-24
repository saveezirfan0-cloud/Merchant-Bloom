import { ActionForm } from "@/components/ActionForm";
import { Muted } from "@/components/fields";
import { Card, TextLink } from "@/components/ui";
import { dateOnly, dateTime } from "@/lib/format";
import { createClient } from "@/lib/supabase/server";
import { takeCalendarTime } from "../meetings/actions";
import { keepCrmTime } from "./calendar-actions";

export type Conflict = { item: number; kind: "meeting" | "task"; record_id: string; what: "moved" | "deleted"; title: string; crm_start: string; crm_end: string; crm_all_day: boolean; cal_start: string | null; cal_end: string | null; cal_all_day: boolean | null; movable: boolean };
/** A timed task sits in the calendar up to its deadline, so its end is what counts. */
const when = (kind: string, start: string, end: string, allDay: boolean | null) => (allDay ? dateOnly(start.slice(0, 10)) : dateTime(kind === "task" ? end : start));

/** Events the person moved or deleted in their own calendar. The CRM time stands until they say otherwise. */
export async function CalendarConflicts({ only }: { only?: "meeting" }) {
  const { data } = await (await createClient()).rpc("calendar_conflicts");
  const list = ((data ?? []) as Conflict[]).filter((c) => !only || c.kind === only);
  if (!list.length) return null;
  return (
    <Card title="Changed in your calendar" description="The CRM kept its own time." padded={false} className={only && "mb-6"}><ul className="divide-y divide-slate-100">{list.map((c) => (
      <li key={c.item} className="flex flex-wrap items-start justify-between gap-3 px-5 py-3 text-sm">
        <div><TextLink href={c.kind === "task" ? `/tasks/${c.record_id}` : `/meetings?id=${c.record_id}`}>{c.title}</TextLink>
          <Muted>CRM: {c.kind === "task" ? "due " : ""}{when(c.kind, c.crm_start, c.crm_end, c.crm_all_day)}. Your calendar: {c.what === "deleted" ? "deleted" : when(c.kind, c.cal_start!, c.cal_end!, c.cal_all_day)}.</Muted>
          {c.kind === "task" && <Muted>The deadline still counts. To change it, open the task.</Muted>}</div>
        <div className="flex flex-wrap gap-2"><ActionForm action={keepCrmTime.bind(null, c.item)} submit="Keep CRM time" variant="secondary" />{c.movable && <ActionForm action={takeCalendarTime.bind(null, c.item)} submit="Use calendar time" variant="ghost" />}</div>
      </li>))}</ul></Card>
  );
}
