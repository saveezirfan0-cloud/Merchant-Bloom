import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { randomUUID } from "node:crypto";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Field, Select } from "@/components/fields";
import { Alert, Card, PageHeader, TextLink, input } from "@/components/ui";
import { team } from "@/lib/people";
import { createCase } from "../actions";

export const metadata: Metadata = { title: "Open a case" };

export default async function NewCase({ searchParams }: { searchParams: Promise<{ type?: string; merchant?: string; application?: string }> }) {
  const s = await requireRole("owner", "staff"), sp = await searchParams, sb = await createClient(), merchant = sp.merchant || null;
  const { data: t } = await sb.from("case_types").select("*").eq("code", sp.type ?? "").eq("active", true).maybeSingle();
  if (!t) redirect("/cases");
  const [{ data: choices }, { data: m }, people] = await Promise.all([sb.rpc("case_template_choices", { p_type: t.code, p_merchant: merchant }), merchant ? sb.from("merchants").select("dba_name, mid").eq("id", merchant).maybeSingle() : Promise.resolve({ data: null }), team()]);
  const list = (choices ?? []) as { template_id: string; name: string; version: number; scope: string; preselected: boolean; steps: number }[], first = list.find((c) => c.preselected);
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/cases">← Cases</TextLink>} title={t.label} description={`${t.description ?? t.category}${m ? `. ${m.dba_name}, MID ${m.mid}` : ""}`} />
      <Card className="max-w-3xl"><ActionForm action={createCase} submit="Open case" resetOnOk={false}>
        {/* The key stops a double click from opening two cases. */}
        <input type="hidden" name="open_key" value={randomUUID()} /><input type="hidden" name="type_code" value={t.code} /><input type="hidden" name="merchant_id" value={merchant ?? ""} /><input type="hidden" name="application_id" value={sp.application ?? ""} />
        <Field label="Subject" name="subject" required minLength={3} defaultValue={m ? `${t.label}, ${m.dba_name}` : t.label} /><Field label="Details"><textarea name="description" rows={3} className={input} /></Field>
        {!first && <Alert tone="amber">This type has no default steps. Choose a template, or open it without steps and say why.</Alert>}
        <div className="grid gap-3 sm:grid-cols-2"><Field label="Steps"><Select name="template_id" required empty="Choose…" options={[...list.map((c) => [c.template_id, `${c.name} v${c.version}, ${c.steps} steps, ${c.scope}${c.preselected ? " (default)" : ""}`] as const), ["none", "No steps"] as const]} defaultValue={first?.template_id} /></Field><Field label="Why no steps" name="choice_reason" hint="Only when you chose no steps" />
          <Field label="Owner"><Select name="assigned_to" options={people.options} defaultValue={s.userId} /></Field><Field label="Backup"><Select name="backup_to" options={people.options} empty="Default" /></Field><Field label="Priority"><Select name="priority" options={["low", "normal", "high", "critical"]} defaultValue="normal" /></Field><Field label="Deadline (Eastern)" type="datetime-local" name="due_at" /></div></ActionForm></Card>
    </>
  );
}
