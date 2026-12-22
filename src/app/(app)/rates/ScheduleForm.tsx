import { ActionForm } from "@/components/ActionForm";
import { Field, Select } from "@/components/fields";
import { RowsEditor } from "@/components/RowsEditor";
import { BRANDS, CARDS, FEES, MODELS, TIERS } from "@/lib/lists";
import type { Option } from "@/components/fields";
import { saveSchedule } from "./actions";

export type Schedule = { id: string; program_id: string; side: string; name: string; model: string; reference_pct: number | null; effective_from: string; source_ref: string; source_date: string; status: string };
export type Line = { fee: string; brand: string; card: string; tier: string; state: string; pct: number | null; amount: number | null; waived_until: string | null; waiver_note: string | null };
const START = ["discount", "authorization", "batch", "chargeback", "monthly", "statement", "pci", "minimum"].map((fee) => ({ fee, brand: "any", card: "any", tier: "any", state: "unknown", pct: "", amount: "", waived_until: "", waiver_note: "" }));

/** A draft is edited in place; an approved schedule starts a new version. */
export function ScheduleForm({ schedule, lines, programs, day }: { schedule?: Schedule; lines?: Line[]; programs: readonly Option[]; day: string }) {
  const draft = schedule?.status === "draft";
  return (
    <ActionForm action={saveSchedule} submit={!schedule ? "Save as a draft" : draft ? "Save the draft" : "Save as a new version"} resetOnOk={false}>
      {schedule && <input type="hidden" name={draft ? "id" : "replaces_id"} value={schedule.id} />}
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        {schedule ? <><input type="hidden" name="program_id" value={schedule.program_id} /><input type="hidden" name="side" value={schedule.side} /></> : <><Field label="Program"><Select name="program_id" required empty="Choose…" options={programs} /></Field><Field label="Whose rates"><Select name="side" options={[["merchant", "What the merchant pays"], ["buy", "What we pay (buy rates)"]]} defaultValue="merchant" /></Field></>}
        <Field label="Name" name="name" required minLength={2} defaultValue={schedule?.name} /><Field label="Pricing model"><Select name="model" options={MODELS} defaultValue={schedule?.model ?? "interchange_plus"} /></Field>
        <Field label="Takes effect" type="date" name="effective_from" required defaultValue={draft ? schedule.effective_from : day} /><Field label="Source" name="source_ref" required minLength={3} defaultValue={schedule?.source_ref} placeholder="Schedule A, page 2" /><Field label="Date of the source" type="date" name="source_date" required defaultValue={schedule?.source_date ?? day} /><Field label="Reference rate % (ERR only)" name="reference_pct" inputMode="decimal" defaultValue={schedule?.reference_pct ?? ""} />
      </div>
      <RowsEditor name="lines" add="Add a fee" blank={{ fee: "discount", state: "known" }} columns={[{ key: "fee", label: "Fee", type: "select", options: FEES }, { key: "brand", label: "Brand", type: "select", options: BRANDS }, { key: "card", label: "Card", type: "select", options: CARDS }, { key: "tier", label: "Tier", type: "select", options: TIERS },
        { key: "state", label: "Known?", type: "select", options: [["known", "Known"], ["unknown", "Unknown"], ["not_applicable", "Not charged"]] }, { key: "pct", label: "%", type: "number" }, { key: "amount", label: "$", type: "number" }, { key: "waived_until", label: "Waived until", type: "date" }, { key: "waiver_note", label: "Why waived" }]}
        initial={(lines ?? START).map((l) => ({ fee: l.fee, brand: l.brand, card: l.card, tier: l.tier, state: l.state, pct: String(l.pct ?? ""), amount: String(l.amount ?? ""), waived_until: l.waived_until ?? "", waiver_note: l.waiver_note ?? "" }))} />
      <p className="text-xs text-slate-500">Mark a fee you do not have in writing as unknown. A calculation then says it is incomplete instead of counting it as zero.</p>
    </ActionForm>
  );
}
