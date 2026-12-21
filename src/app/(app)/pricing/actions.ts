"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, num, opt, revalidate, str } from "@/lib/form";
import { money } from "@/lib/format";

const MODES = ["marginal", "all_volume", "flat", "pct_fixed"] as const;

function parseBands(text: string) {
  // One band per line: "upto,rate" — leave upto empty for the last band.
  const bands = text.split(/\r?\n/).map((l) => l.trim()).filter(Boolean).map((l) => {
    const [upto, rate] = l.split(/[,\s]+/);
    return { upto: upto === "" || upto === "-" || /^(rest|above|\*)$/i.test(upto) ? null : Number(upto), rate: Number(rate) };
  });
  if (bands.some((b) => Number.isNaN(b.rate) || (b.upto !== null && Number.isNaN(b.upto)))) return null;
  return bands;
}

export async function createSchedule(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner");
  const mode = str(fd, "mode") as (typeof MODES)[number];
  if (!MODES.includes(mode)) return { error: "Choose a pricing type." };
  const bands = mode === "marginal" || mode === "all_volume" ? parseBands(str(fd, "bands")) : [];
  if (!bands) return { error: 'Bands must be one per line as "up to, rate" (e.g. 1000, 1.20). Use "rest, 1.00" for the last band.' };
  const supabase = await createClient();
  const { error } = await supabase.from("pricing_schedules").insert({
    name: str(fd, "name", 120), mode, bands,
    processor_id: opt(fd, "processor_id"), program_id: opt(fd, "program_id"),
    flat_rate: num(fd, "flat_rate"), pct: num(fd, "pct"), fixed_fee: num(fd, "fixed_fee"), min_fee: num(fd, "min_fee"),
    reference_rate: s.isOwner ? num(fd, "reference_rate") : null,
  });
  if (error) return { error: error.message };
  revalidate("/pricing");
  return { ok: "Schedule saved." };
}

export async function calculate(scheduleId: string, _p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner", "staff");
  const units = num(fd, "units") ?? 0;
  const txns = str(fd, "txns").split(/[\s,;]+/).filter(Boolean).map(Number).filter((n) => !Number.isNaN(n));
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("schedule_cost", { p_schedule_id: scheduleId, p_units: units, p_txn_amounts: txns.length ? txns : null });
  if (error) return { error: error.message };
  let msg = `Cost: ${money(data as number)}`;
  if (s.isOwner) {
    const { data: sv } = await supabase.rpc("schedule_savings", { p_schedule_id: scheduleId, p_units: units });
    const r = sv as { reference: number; savings: number } | null;
    if (r) msg += ` · Reference ${money(r.reference)} · Savings ${money(r.savings)} (owner only)`;
  }
  return { ok: msg };
}

export async function allocate(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const total = num(fd, "total");
  const weights = str(fd, "weights").split(/[\s,;]+/).filter(Boolean).map(Number);
  if (total === null || !weights.length || weights.some(Number.isNaN)) return { error: "Enter a total and the weights." };
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("allocate_weighted", { p_total: total, p_weights: weights });
  if (error) return { error: error.message };
  return { ok: (data as number[]).map((v, i) => `${weights[i]} → ${money(v)}`).join(" · ") };
}
