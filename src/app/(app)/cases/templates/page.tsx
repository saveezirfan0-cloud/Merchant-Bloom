import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { RowsEditor } from "@/components/RowsEditor";
import { Badge, Card, PageHeader, TextLink } from "@/components/ui";
import { programOptions } from "@/lib/people";
import { addCaseType, saveTemplate } from "../actions";

export const metadata: Metadata = { title: "Case types and steps" };
type T = { title: string; department?: string; instructions?: string; days: number | string; required?: boolean; attachment?: boolean; checks?: { section?: string; label: string; required?: boolean }[] };

export default async function Templates({ searchParams }: { searchParams: Promise<{ from?: string; type?: string }> }) {
  const s = await requireRole("owner", "staff"), sp = await searchParams, sb = await createClient();
  const [{ data: types }, { data: list }, programs] = await Promise.all([sb.from("case_types").select("*").order("sort"), sb.from("case_templates").select("*").eq("active", true).order("name"), programOptions()]);
  const from = (list ?? []).find((x) => x.id === sp.from), prog = (id: string | null) => (id ? programs.find((p) => p.id === id)?.label ?? "Private program" : "Every program");
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/cases">← Cases</TextLink>} title="Case types and steps" description="A processor's own steps win over the general ones. A case keeps the version it was opened with." />
      <div className="space-y-6">
        <Card padded={false}><DataTable head={["Type", "Department", "Steps for each program", ""]} rows={(types ?? []).map((t) => { const own = (list ?? []).filter((x) => x.type_code === t.code); return [<div key="t"><b>{t.label}</b><Muted>{t.category}. {t.description}</Muted></div>, t.department ?? "—", own.length ? <ul key="l" className="space-y-1">{own.map((x) => <li key={x.id}>{s.isOwner ? <TextLink href={`/cases/templates?from=${x.id}#edit`}>{x.name}</TextLink> : x.name} v{x.version}, {(x.tasks as T[]).length} steps {x.is_default && <Badge tone="green">default</Badge>}<Muted>{prog(x.program_id)}</Muted></li>)}</ul> : <span key="l" className="text-slate-500">None. Opening one needs a choice.</span>, s.isOwner ? <TextLink key="n" href={`/cases/templates?type=${t.code}#edit`}>Add steps</TextLink> : null]; })} /></Card>
        {s.isOwner && (from || sp.type) && <div id="edit"><Card title={from ? `Change ${from.name}` : "New steps"} description="Checks are separated by semicolons. Write “Section: check” to group them and end one with ? to make it optional."><ActionForm key={sp.from ?? sp.type} action={saveTemplate} submit={from ? "Save as a new version" : "Save"} resetOnOk={false}>
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4"><Field label="Case type"><Select name="type_code" required options={(types ?? []).map((t) => [t.code, t.label] as const)} defaultValue={from?.type_code ?? sp.type} /></Field><Field label="Program"><Select name="program_id" empty="Every program" options={programs.map((p) => [p.id, p.label] as const)} defaultValue={from?.program_id} /></Field><Field label="Name" name="name" required minLength={2} defaultValue={from?.name} hint={from ? "Keep the name to replace this version" : undefined} /><Field label="Description" name="description" defaultValue={from?.description ?? ""} /></div>
          <Check name="is_default" defaultChecked={from?.is_default}>Use by default</Check>
          <RowsEditor name="tasks" add="Add a step" blank={{ required: true, days: "1" }} columns={[{ key: "title", label: "Step", wide: true }, { key: "department", label: "Department" }, { key: "days", label: "Due after days", type: "number" }, { key: "instructions", label: "Instructions", wide: true }, { key: "checks", label: "Checks", wide: true }, { key: "required", label: "Required", type: "check" }, { key: "attachment", label: "Needs a document", type: "check" }]}
            initial={((from?.tasks ?? []) as T[]).map((t) => ({ title: t.title, department: t.department ?? "", days: String(t.days), instructions: t.instructions ?? "", required: t.required !== false, attachment: !!t.attachment, checks: (t.checks ?? []).map((c) => `${c.section ? `${c.section}: ` : ""}${c.label}${c.required === false ? "?" : ""}`).join("; ") }))} /></ActionForm></Card></div>}
        {s.isOwner && <Card title="Add a case type"><ActionForm action={addCaseType} submit="Add" variant="secondary" inline><Field label="Name" name="label" required minLength={3} /><Field label="Group" name="category" required placeholder="Account changes" /><Field label="Department" name="department" /><Field label="Description" name="description" /><Field label="Handled as"><Select name="case_kind" options={["support", "dispute", "equipment", "feed", "reconciliation", "question"]} defaultValue="support" /></Field></ActionForm></Card>}
      </div>
    </>
  );
}
