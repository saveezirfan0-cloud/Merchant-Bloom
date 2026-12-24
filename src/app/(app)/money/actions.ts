"use server";
import { requireRole } from "@/lib/auth";
import { type FormState, badNumber, num, rpc, str } from "@/lib/form";
import { money } from "@/lib/format";

export async function closeStatement(kind: string, payeeId: string, period: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("close_payee_period", { p_kind: kind, p_payee_id: payeeId, p_period: period }, (d) => {
    const r = d as { earnings: number; true_up: number; recovered: number; payable: number; carried_out: number };
    return `Closed: earned ${money(r.earnings)}${Number(r.true_up) ? `, changes to earlier months ${money(r.true_up)}` : ""}, recovered ${money(r.recovered)}, payable ${money(r.payable)}${r.carried_out > 0 ? `, ${money(r.carried_out)} carried forward` : ""}.`;
  }, ["/money", "/payouts"]);
}

export async function saveExpectation(processorId: string, period: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "fees", "company_pct", "costs", "parent_pct");
  if (bad) return { error: bad };
  const fees = num(fd, "fees"), pct = num(fd, "company_pct");
  if (fees === null || pct === null) return { error: "Enter the fees and our share." };
  return rpc("save_expectation", { p_processor_id: processorId, p_period: period, p_fees: fees, p_costs: num(fd, "costs") ?? 0, p_company_pct: pct,
    p_parent_pct: num(fd, "parent_pct"), p_evidence: str(fd, "evidence", 300) }, "Saved. An earlier version stays on record.", ["/money", "/payouts"]);
}

export async function settleGap(expectationId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("settle_contract_gap", { p_expectation_id: expectationId, p_note: str(fd, "note", 500) }, "Settled and logged.", ["/money", "/payouts"]);
}
