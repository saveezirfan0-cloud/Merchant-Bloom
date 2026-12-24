import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, TextLink, button, table } from "@/components/ui";
import { dateTime, periodLabel } from "@/lib/format";
import { LockPeriodForm, MfaPolicyForm } from "./SettingsForms";
import { ActionForm } from "@/components/ActionForm";
import { Check, Field, Select } from "@/components/fields";
import { team } from "@/lib/people";
import { saveOps, unlockPeriod } from "./actions";

export const metadata: Metadata = { title: "Settings" };

type Lock = { period: string; note: string | null; locked_by: string | null; locked_at: string };

export default async function SettingsPage() {
  const s = await requireRole("owner");
  const supabase = await createClient();
  const [{ data: locksRaw }, { data: people }, { data: ops }, people2] = await Promise.all([
    supabase.from("period_locks").select("*").order("period", { ascending: false }),
    supabase.from("profiles").select("id, full_name, email"),
    supabase.from("ops_settings").select("*").maybeSingle(), team(),
  ]);
  const locks = (locksRaw ?? []) as Lock[];
  const names = new Map((people ?? []).map((p) => [p.id as string, (p.full_name ?? p.email) as string]));
  const now = new Date();
  const lastMonth = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - 1, 1)).toISOString().slice(0, 7);

  return (
    <>
      <PageHeader title="Settings" description="Security and month-end controls. Only the owner sees this page." />
      <div className="grid gap-6 lg:grid-cols-2">
        <Card title="Two-factor authentication" description={<>Your session: {s.aal === "aal2" ? <Badge tone="green">verified with two-factor</Badge> : <Badge tone="gray">password only</Badge>} · <TextLink href="/account">Your account</TextLink></>}>
          <MfaPolicyForm policy={s.allMfaRequired ? "all" : s.staffMfaRequired ? "staff" : "off"} ownerHasMfa={s.aal === "aal2"} />
        </Card>
        <Card title="Close a month" description="A closed month refuses new imports, corrections and voids, so paid-out figures can't change. Reopening is logged.">
          <LockPeriodForm defaultPeriod={lastMonth} />
        </Card>
      </div>

      <Card title="Daily operations" className="mt-6">
        <ActionForm action={saveOps} submit="Save" resetOnOk={false}>
          <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
            <Field label="New cases go to"><Select name="case_owner" options={people2.options} empty="Nobody" defaultValue={ops?.case_owner ?? ""} /></Field><Field label="Backup person"><Select name="backup_person" options={people2.options} empty="Nobody" defaultValue={ops?.backup_person ?? ""} /></Field>
            <Field label="Case deadline, hours" type="number" min={1} max={720} name="case_default_hours" defaultValue={ops?.case_default_hours} required /><Field label="Check mailboxes every, minutes" type="number" min={1} max={60} name="mailbox_poll_minutes" defaultValue={ops?.mailbox_poll_minutes} required />
            <Field label="AI spending limit a month, $" name="ai_monthly_cap_usd" inputMode="decimal" defaultValue={ops?.ai_monthly_cap_usd} required /><Field label="AI uses data up to, days old" type="number" min={1} max={365} name="ai_max_data_age_days" defaultValue={ops?.ai_max_data_age_days} required />
            <Field label="Ask about a meeting after, minutes" hint="Then you hear about meetings without an outcome." type="number" min={0} max={1440} name="meeting_grace_minutes" defaultValue={ops?.meeting_grace_minutes} required />
          </div>
          <div className="flex flex-wrap gap-6"><Check name="ai_enabled" defaultChecked={ops?.ai_enabled}>AI may draft replies for a person to approve</Check><Check name="backup_expected" defaultChecked={ops?.backup_expected}>Alert me when the nightly backup is missed</Check><Check name="alert_email" defaultChecked={ops?.alert_email}>E-mail a person when an alert was not shown on their screen within 15 minutes</Check></div>
        </ActionForm>
      </Card>

      <Card title="Closed months" className="mt-6" padded={false}>
        {locks.length ? (
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>Month</th><th className={table.th}>Note</th><th className={table.th}>Closed</th><th className={table.th}><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {locks.map((l) => (
                  <tr key={l.period} className={table.row}>
                    <td className={table.td}><Badge tone="blue">{periodLabel(l.period)}</Badge></td>
                    <td className={table.td + " whitespace-normal"}>{l.note ?? "—"}</td>
                    <td className={table.td}>{dateTime(l.locked_at)}{l.locked_by ? ` · ${names.get(l.locked_by) ?? "—"}` : ""}</td>
                    <td className={table.td + " text-right"}>
                      <form action={unlockPeriod.bind(null, l.period)}><button className={button("secondary")}>Reopen</button></form>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : <EmptyState title="No closed months">Close a month once its residuals have been paid out.</EmptyState>}
      </Card>
    </>
  );
}
