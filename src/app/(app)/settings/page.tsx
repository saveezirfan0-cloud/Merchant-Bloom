import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, TextLink, button, table } from "@/components/ui";
import { dateTime, periodLabel } from "@/lib/format";
import { LockPeriodForm, MfaPolicyForm } from "./SettingsForms";
import { unlockPeriod } from "./actions";

export const metadata: Metadata = { title: "Settings" };

type Lock = { period: string; note: string | null; locked_by: string | null; locked_at: string };

export default async function SettingsPage() {
  const s = await requireRole("owner");
  const supabase = await createClient();
  const [{ data: locksRaw }, { data: people }] = await Promise.all([
    supabase.from("period_locks").select("*").order("period", { ascending: false }),
    supabase.from("profiles").select("id, full_name, email"),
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

      <Card title="Closed months" className="mt-6" padded={false}>
        {locks.length ? (
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>Month</th><th className={table.th}>Note</th><th className={table.th}>Closed</th><th className={table.th}></th></tr></thead>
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
