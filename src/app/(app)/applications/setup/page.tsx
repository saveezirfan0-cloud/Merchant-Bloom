import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { RowsEditor, type Column } from "@/components/RowsEditor";
import { Badge, Card, PageHeader, TextLink, button } from "@/components/ui";
import { dateOnly, words } from "@/lib/format";
import { FIELD_TYPES, PROOFS, RULE_KINDS } from "@/lib/lists";
import { programOptions } from "@/lib/people";
import { today } from "@/lib/time";
import { addRule, retireRule, saveForm } from "../actions";

export const metadata: Metadata = { title: "Application forms and rules" };
type F = { key: string; label: string; section?: string; type: string; required?: boolean; may_be_na?: boolean; mix?: string; options?: string[]; needs_when?: { field: string; above?: number; is?: string } };
const COLS: Column[] = [{ key: "label", label: "Field", wide: true }, { key: "key", label: "Key", placeholder: "automatic" }, { key: "section", label: "Section" }, { key: "type", label: "Type", type: "select", options: FIELD_TYPES }, { key: "required", label: "Required", type: "check" }, { key: "may_be_na", label: "N/A allowed", type: "check" }, { key: "options", label: "Choices", wide: true, placeholder: "a, b, c" }, { key: "mix", label: "100% group" }, { key: "when", label: "Required when", placeholder: "field = yes" }];

export default async function Setup({ searchParams }: { searchParams: Promise<{ program?: string }> }) {
  const s = await requireRole("owner", "staff"), sp = await searchParams, sb = await createClient();
  const [{ data: forms }, { data: rules }, programs] = await Promise.all([sb.from("application_templates").select("*").order("program_id", { nullsFirst: true }).order("version", { ascending: false }), sb.from("program_rules").select("*").order("created_at", { ascending: false }).limit(500), programOptions()]);
  const name = (id: string | null) => (id ? programs.find((p) => p.id === id)?.label ?? "Private program" : "Every program without its own form"), current = (forms ?? []).find((f) => f.active && (f.program_id ?? "") === (sp.program ?? "")) ?? (forms ?? []).find((f) => f.active && !f.program_id);
  const rows = ((current?.fields ?? []) as F[]).map((f) => ({ label: f.label, key: f.key, section: f.section ?? "", type: f.type, required: !!f.required, may_be_na: !!f.may_be_na, options: (f.options ?? []).join(", "), mix: f.mix ?? "", when: f.needs_when ? `${f.needs_when.field} ${f.needs_when.above !== undefined ? `> ${f.needs_when.above}` : `= ${f.needs_when.is}`}` : "" }));
  const shown = (rules ?? []).filter((r) => !sp.program || r.program_id === sp.program);
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/applications">← Applications</TextLink>} title="Forms and eligibility rules" description="Each processor asks for different things. Record what its current paper form and policy say, with the source, so a changed form becomes a new version instead of a rewrite."
        actions={<form className="flex gap-2"><Select name="program" ariaLabel="Program" empty="General form" options={programs.map((p) => [p.id, p.label] as const)} defaultValue={sp.program} className="w-64" /><button className={button("secondary")}>Show</button></form>} />
      <div className="space-y-6">
        <Card title="Eligibility rules" padded={false}><DataTable head={["Program", "Rule", "Source", "Valid", ""]} empty="No rules recorded. Applications to this program show eligibility as unknown." rowKeys={shown.map((r) => r.id)} rows={shown.map((r) => [name(r.program_id), <div key="r"><b>{RULE_KINDS.find((k) => k[0] === r.kind)?.[1]}</b> {r.mode}<Muted>{r.value}</Muted></div>, <div key="s" className="text-xs">{r.source_ref}<Muted>{dateOnly(r.evidence_on)}</Muted></div>,
          r.superseded_at ? <Badge key="v">retired {dateOnly(r.superseded_at)}</Badge> : r.expires_on && r.expires_on < today() ? <Badge key="v" tone="red">evidence expired</Badge> : <Badge key="v" tone="green">{r.expires_on ? `until ${dateOnly(r.expires_on)}` : "current"}</Badge>, s.isOwner && !r.superseded_at ? <ActionForm key="x" action={retireRule.bind(null, r.id)} submit="Retire" variant="ghost" /> : null])} /></Card>
        {s.isOwner && <Card title="Add a rule" description="Lists use commas, such as NY, NJ, CT. A channel rule uses the field key, such as entry_keyed."><ActionForm action={addRule} submit="Add rule"><div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
          <Field label="Program"><Select name="program_id" required empty="Choose…" options={programs.map((p) => [p.id, p.label] as const)} defaultValue={sp.program} /></Field><Field label="About"><Select name="kind" options={RULE_KINDS} defaultValue="state" /></Field><Field label="Effect"><Select name="mode" options={[["allow", "Only these"], ["block", "Not these"], ["require", "Required"], ["limit", "Limit"], ["note", "Read before submitting"]]} defaultValue="allow" /></Field><Field label="Value" name="value" required />
          <Field label="Source" name="source_ref" required minLength={3} placeholder="Policy document, page, e-mail" /><Field label="Date of the source" type="date" name="evidence_on" required defaultValue={today()} /><Field label="Check again by" type="date" name="expires_on" /></div></ActionForm></Card>}
        <Card title={`${current?.name ?? "Form"}, version ${current?.version ?? "–"}`} description={name(current?.program_id ?? null)}>
          {s.isOwner ? <ActionForm key={`${sp.program}${current?.id}`} action={saveForm} submit="Save as a new version" resetOnOk={false}><input type="hidden" name="program" value={sp.program ?? ""} />
            <div className="grid gap-3 sm:grid-cols-2"><Field label="Name" name="name" required defaultValue={sp.program && current?.program_id !== sp.program ? `${name(sp.program)} application` : current?.name} /><Field label="Source or note" name="note" defaultValue={current?.note ?? ""} placeholder="Which paper form this follows, and its date" /></div>
            <RowsEditor name="fields" columns={COLS} initial={rows} add="Add a field" blank={{ type: "text" }} />
            <fieldset className="flex flex-wrap gap-x-5 gap-y-1"><legend className="mb-1 text-sm font-medium">Proofs needed</legend>{PROOFS.map(([v, l]) => <Check key={v} name="proof" value={v} defaultChecked={(current?.proofs ?? []).includes(v)}>{l}</Check>)}<Check name="physical" defaultChecked={current?.physical_address_required}>A street address, not a P.O. box</Check></fieldset></ActionForm>
            : <ul className="columns-2 text-sm">{rows.map((r) => <li key={r.key}>{r.label}{r.required ? " *" : ""} <span className="text-xs text-slate-500">{words(r.type)}</span></li>)}</ul>}
          <details className="mt-4 text-xs"><summary className="cursor-pointer text-slate-600">Every version</summary><ul className="mt-2 space-y-1">{(forms ?? []).map((f) => <li key={f.id}>{name(f.program_id)}: {f.name} v{f.version} {f.active && <Badge tone="green">current</Badge>} {dateOnly(f.created_at)}</li>)}</ul></details></Card>
      </div>
    </>
  );
}
