import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Badge, Card, PageHeader, TextLink } from "@/components/ui";
import { dateTime } from "@/lib/format";
import { accountOptions, team } from "@/lib/people";
import { addMeeting, recordOutcome } from "./actions";

export const metadata: Metadata = { title: "Meetings" };

export default async function Meetings() {
  const s = await requireRole("owner", "staff");
  const sb = await createClient();
  const [{ data }, people, accounts] = await Promise.all([
    sb.from("meetings").select("id, title, with_name, location, starts_at, owner_id, merchant_id, status, outcome").order("starts_at", { ascending: false }).limit(200), team(), accountOptions()]);
  const now = Date.now();
  return (
    <>
      <PageHeader title="Meetings" description="Calls and visits, with their outcome and next step." />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className="lg:col-span-2"><DataTable head={["When", "Meeting", "Outcome"]} empty="No meetings yet" rowKeys={(data ?? []).map((m) => m.id)} rows={(data ?? []).map((m) => [
          <>{dateTime(m.starts_at)}<Muted>{people.name(m.owner_id)}</Muted></>,
          <>{m.merchant_id ? <TextLink href={`/merchants/${m.merchant_id}`}>{m.title}</TextLink> : <span className="font-medium text-slate-900">{m.title}</span>}<Muted>{[m.with_name, m.location].filter(Boolean).join(" · ")}</Muted></>,
          m.outcome ? <><Badge tone={m.status === "held" ? "green" : "gray"}>{m.status}</Badge><p className="mt-1 max-w-sm">{m.outcome}</p></>
            : Date.parse(m.starts_at) > now ? <Badge tone="blue">scheduled</Badge>
            : <ActionForm action={recordOutcome.bind(null, m.id)} submit="Record" variant="secondary" className="min-w-56">
                <Select name="status" options={["held", "missed", "cancelled"]} defaultValue="held" ariaLabel="What happened" /><Field label="Outcome" name="outcome" required /><Field label="Next step (makes a task)" name="next" /><Field label="Due" type="date" name="next_due" />
              </ActionForm>])} /></Card>
        <Card title="New meeting"><ActionForm action={addMeeting} submit="Add meeting">
          <Field label="Title" name="title" required /><Field label="With" name="with_name" /><Field label="Starts (Eastern Time)" type="datetime-local" name="starts_at" required />
          <Field label="Minutes" type="number" name="minutes" defaultValue={30} min={5} max={600} /><Field label="Place or link" name="location" />
          <Field label="Account"><Select name="merchant_id" options={accounts} empty="None" /></Field><Field label="Owner"><Select name="owner_id" options={people.options} defaultValue={s.userId} /></Field>
        </ActionForm></Card>
      </div>
    </>
  );
}
