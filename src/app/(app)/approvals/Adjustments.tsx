import { createClient } from "@/lib/supabase/server";
import { DecisionForm } from "@/components/DecisionForm";
import { Card, EmptyState, TextLink, table } from "@/components/ui";
import { dateTime, money, periodLabel } from "@/lib/format";
import { decideAdjustment } from "./actions";

/** Revisions to closed months: the paid month stays as it was; the difference lands in the next open month. */
export async function Adjustments({ isOwner }: { isOwner: boolean }) {
  const supabase = await createClient();
  const { data } = await supabase.from("line_adjustments").select("*").eq("status", "pending").order("id");
  const list = (data ?? []) as { id: number; residual_line_id: string; from_period: string; to_period: string; previous_amount: number; revised_amount: number; amount_delta: number; partner_delta: number; reason: string; created_at: string }[];
  return (
    <Card title={`Closed-month adjustments waiting · ${list.length}`} className="mt-6" padded={false}
      description="A revision to a month that is already closed never changes what was paid. It becomes a linked adjustment in the next open month.">
      {!list.length ? <EmptyState title="None waiting" /> : (
        <table className={table.table + " w-full"}>
          <thead><tr><th className={table.th}>Line</th><th className={table.th}>Months</th><th className={table.thRight}>Residual change</th><th className={table.thRight}>Partner change</th><th className={table.th}>Reason</th><th className={table.th}><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>{list.map((a) => (
            <tr key={a.id} className="align-top">
              <td className={table.td}><TextLink href={`/residuals/${a.residual_line_id}`}>View line</TextLink><div className="text-xs text-slate-500">{dateTime(a.created_at)}</div></td>
              <td className={table.td}>{periodLabel(a.from_period)} → {periodLabel(a.to_period)}</td>
              <td className={table.tdRight}>{money(a.previous_amount)} → {money(a.revised_amount)}<div className="text-xs">{money(a.amount_delta)}</div></td>
              <td className={table.tdRight}>{money(a.partner_delta)}</td>
              <td className={table.td + " whitespace-normal"}>{a.reason}</td>
              <td className={table.td}>{isOwner ? <DecisionForm compact action={decideAdjustment.bind(null, a.id)} /> : <span className="text-xs text-slate-500">Owner review</span>}</td>
            </tr>))}
          </tbody>
        </table>
      )}
    </Card>
  );
}
