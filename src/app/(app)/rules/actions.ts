"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, str } from "@/lib/form";
import { money } from "@/lib/format";

type Step = { seq: number; payee_kind: string; payee_id: string; pct: number; basis: string; rate: number | null; as_referrer: boolean };
const BASES = ["remainder", "original", "after_fixed"];

function readSteps(fd: FormData): Step[] | string {
  const steps: Step[] = [];
  for (let i = 1; i <= 4; i++) {
    const payee = str(fd, `payee_${i}`);
    if (!payee) continue;
    const [who, id] = payee.split(":");
    const as_referrer = who === "referrer", kind = as_referrer ? "staff" : who;
    const pct = num(fd, `pct_${i}`);
    const basis = str(fd, `basis_${i}`);
    if (basis === "per_item") {
      if (pct === null || pct <= 0) return `Step ${i}: enter the dollars per item.`;
      steps.push({ seq: steps.length + 1, payee_kind: kind, payee_id: id, pct: 0, basis, rate: pct, as_referrer });
      continue;
    }
    if (pct === null || pct < 0 || pct > 100) return `Step ${i}: enter a percentage from 0 to 100.`;
    steps.push({ seq: steps.length + 1, payee_kind: kind, payee_id: id, pct, basis: BASES.includes(basis) ? basis : "remainder", rate: null, as_referrer });
  }
  return steps.length ? steps : "Add at least one step.";
}

function describe(r: { allocations: { seq: number; amount: number }[]; retained: number; over_allocated: boolean }) {
  return r.allocations.map((a) => `Step ${a.seq}: ${money(a.amount)}`).join(" · ") + ` · House keeps ${money(r.retained)}${r.over_allocated ? " (over-allocated!)" : ""}`;
}

export async function previewRule(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const bad = badNumber(fd, "amount", "items");
  if (bad) return { error: bad };
  const amount = num(fd, "amount");
  if (amount === null) return { error: "Enter an amount to preview." };
  const ruleId = opt(fd, "rule_id");
  const steps = ruleId ? null : readSteps(fd);
  if (typeof steps === "string") return { error: steps };
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("preview_split", { p_amount: amount, p_rule_id: ruleId, p_steps: steps, p_items: num(fd, "items") ?? 0 });
  if (error) return { error: error.message };
  return { ok: `Preview on ${money(amount)} — nothing posted. ${describe(data)}` };
}

export async function createRule(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const steps = readSteps(fd);
  if (typeof steps === "string") return { error: steps };
  const scope = str(fd, "scope");
  const [kind, id] = scope.split(":");
  if (!id || !["merchant", "iso"].includes(kind)) return { error: "Choose which account or partner the rule applies to." };
  const from = str(fd, "effective_from");
  if (!from) return { error: "Choose the start date." };
  const supabase = await createClient();
  const { data: rule, error } = await supabase.from("split_rules").insert({
    name: str(fd, "name", 120) || "Split rule", merchant_id: kind === "merchant" ? id : null, iso_partner_id: kind === "iso" ? id : null,
    effective_from: from, effective_to: opt(fd, "effective_to"), partial_month: str(fd, "partial_month") === "whole_month" ? "whole_month" : "hold",
    over_allocation_reason: opt(fd, "over_allocation_reason", 500),
  }).select("id").single();
  if (error) return { error: error.message };
  const { error: e2 } = await supabase.from("split_rule_steps").insert(steps.map((st) => ({ ...st, rule_id: rule.id })));
  if (e2) {
    await supabase.from("split_rules").update({ active: false }).eq("id", rule.id);
    return { error: e2.message };
  }
  revalidate("/rules");
  return { ok: "Rule saved. It applies when the owner runs “Apply split rules” for a published month." };
}

export async function endRule(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const supabase = await createClient();
  const to = str(fd, "effective_to");
  const { data, error } = await supabase.from("split_rules").update(to ? { effective_to: to } : { active: false }).eq("id", id).select("id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Not found." };
  revalidate("/rules");
  return { ok: to ? "End date set." : "Rule switched off." };
}
