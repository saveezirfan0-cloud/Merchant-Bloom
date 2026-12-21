"use server";
import { requireRole } from "@/lib/auth";
import { type FormState, rpc } from "@/lib/form";
import { money } from "@/lib/format";

export async function closeStatement(kind: string, payeeId: string, period: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("close_payee_period", { p_kind: kind, p_payee_id: payeeId, p_period: period }, (d) => {
    const r = d as { earnings: number; recovered: number; payable: number; carried_out: number };
    return `Closed: earned ${money(r.earnings)}, recovered ${money(r.recovered)}, payable ${money(r.payable)}${r.carried_out > 0 ? `, ${money(r.carried_out)} carried forward` : ""}.`;
  }, ["/money", "/payouts"]);
}
