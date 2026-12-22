import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, table } from "@/components/ui";
import { dateOnly, money, periodLabel, stageLabel } from "@/lib/format";
import { stageTone } from "@/lib/leads";

export const metadata: Metadata = { title: "My introductions" };

/** Referral partners: their own introductions and their approved compensation. Nothing else. */
export default async function ReferralsPage() {
  await requireRole("referral");
  const supabase = await createClient();
  const [{ data: intros }, { data: statements }] = await Promise.all([
    supabase.rpc("my_referrals"),
    supabase.from("payee_periods").select("period, earnings, true_up, recovered, payable").order("period", { ascending: false }),
  ]);
  type Intro = { ref: string; dba_name: string; stage: string; stage_changed_at: string; introduced_on: string; claim_status: string };
  return (
    <>
      <PageHeader title="My introductions" description="The businesses you introduced and where they are in onboarding. Merchant files and residual details stay private." />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className="lg:col-span-2">
          {!intros?.length ? <EmptyState title="No introductions recorded yet" /> : (
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>Ref</th><th className={table.th}>Business</th><th className={table.th}>Status</th><th className={table.th}>Your claim</th><th className={table.th}>Introduced</th></tr></thead>
              <tbody>{(intros as Intro[]).map((r) => (
                <tr key={r.ref}><td className={table.td + " font-mono text-xs"}>{r.ref}</td><td className={table.td}>{r.dba_name}</td>
                  <td className={table.td}><Badge tone={stageTone(r.stage)}>{stageLabel[r.stage]}</Badge><div className="text-xs text-slate-400">since {dateOnly(r.stage_changed_at)}</div></td>
                  <td className={table.td}><Badge tone={r.claim_status === "accepted" ? "green" : r.claim_status === "rejected" ? "red" : "amber"}>{r.claim_status === "pending" ? "under review" : r.claim_status}</Badge></td>
                  <td className={table.td}>{dateOnly(r.introduced_on)}</td></tr>))}
              </tbody>
            </table>
          )}
        </Card>
        <Card title="Approved compensation" padded={false}>
          {!statements?.length ? <EmptyState title="No closed statements yet" /> : (
            <table className={table.table + " w-full"}><tbody>{statements.map((p) => (
              <tr key={p.period}><td className={table.td}>{periodLabel(p.period)}{Number(p.true_up) !== 0 && <div className="text-xs text-slate-500">Includes changes to earlier months {money(p.true_up)}</div>}</td><td className={table.tdRight}>{money(p.payable)}</td></tr>))}</tbody></table>
          )}
        </Card>
      </div>
    </>
  );
}
