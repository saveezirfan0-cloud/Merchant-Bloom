import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { RowsEditor } from "@/components/RowsEditor";
import { Alert, Badge, Card, PageHeader, TextLink } from "@/components/ui";
import { DS_KINDS } from "@/lib/lists";
import { docusignReady } from "@/lib/server/docusign";
import { saveDsSettings, saveDsTemplate } from "../actions";

export const metadata: Metadata = { title: "DocuSign templates" };

export default async function DsTemplates({ searchParams }: { searchParams: Promise<{ from?: string }> }) {
  const s = await requireRole("owner", "staff"), { from: fromId } = await searchParams, sb = await createClient(), [{ data }, { data: set }] = await Promise.all([sb.from("ds_templates").select("*").order("name").order("version", { ascending: false }), sb.from("ds_settings").select("*").maybeSingle()]), from = (data ?? []).find((t) => t.id === fromId), keys = docusignReady();
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/signing/docusign">← DocuSign</TextLink>} title="Templates and connection" description="The documents themselves live in DocuSign. Here is which one is current, what the CRM fills in, and who has to approve it." />
      <div className="space-y-6">
        {!s.isPrivateOwner && <Alert>Only the designated owner, signed in with two steps, can change this page.</Alert>}
        <Card title="Templates" padded={false}><DataTable head={["Template", "DocuSign template ID", "Rules", ""]} empty="No templates yet" rows={(data ?? []).map((t) => [<div key="t"><b>{t.name}</b> v{t.version} {t.active ? <Badge tone="green">current</Badge> : <Badge>replaced</Badge>}<Muted>{DS_KINDS.find((k) => k[0] === t.kind)?.[1]}</Muted></div>, <span key="x" className="font-mono text-xs">{t.external_id}</span>, <div key="r" className="text-xs">{t.sensitive ? "Owner approves each package" : "No approval needed"}<Muted>{t.needs_company_signer ? "Company signs too. " : ""}{(t.fields as unknown[]).length} filled fields</Muted></div>, s.isPrivateOwner && t.active ? <TextLink key="e" href={`/signing/docusign/templates?from=${t.id}`}>Change</TextLink> : null])} /></Card>
        {s.isPrivateOwner && <><Card title={from ? `Change ${from.name}` : "Add a template"} description="Each DocuSign template must hold exactly one document. Name its roles Signer 1, Guarantor 1, Company 1 and Copy 1, and give its text fields the same labels as the keys below."><ActionForm key={fromId} action={saveDsTemplate} submit={from ? "Save as a new version" : "Add"} resetOnOk={false}>
          <div className="grid gap-3 sm:grid-cols-3"><Field label="Name" name="name" required minLength={2} defaultValue={from?.name} hint={from ? "Keep the name to replace this version" : undefined} /><Field label="Kind"><Select name="kind" options={DS_KINDS} defaultValue={from?.kind ?? "merchant_application"} /></Field><Field label="DocuSign template ID" name="external_id" required minLength={5} defaultValue={from?.external_id} /></div>
          <div className="flex flex-wrap gap-6"><Check name="sensitive" defaultChecked={from?.sensitive ?? true}>The designated owner approves each package</Check><Check name="needs_company_signer" defaultChecked={from?.needs_company_signer}>The company signs too</Check></div>
          <RowsEditor name="fields" add="Add a field" initial={((from?.fields ?? []) as { key: string; label: string; required?: boolean }[]).map((f) => ({ key: f.key, label: f.label, required: !!f.required }))} columns={[{ key: "key", label: "Key (DocuSign label)", placeholder: "legal_name" }, { key: "label", label: "Name shown here", wide: true }, { key: "required", label: "Must be filled", type: "check" }]} /></ActionForm></Card>
        <Card title="Connection" description="The keys stay on the server and are never shown here."><div className="mb-4">{keys ? <Alert tone="green">The server has the DocuSign keys.</Alert> : <Alert tone="amber">The server has no DocuSign keys yet, so nothing can be sent.</Alert>}</div><ActionForm action={saveDsSettings} resetOnOk={false}><div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4"><Field label="Account"><Select name="environment" options={[["sandbox", "Test"], ["production", "Live"]]} defaultValue={set?.environment} /></Field><Field label="Account ID" name="account_ref" defaultValue={set?.account_ref ?? ""} /><Field label="Envelopes in the plan" name="allowance" type="number" min={0} defaultValue={set?.allowance ?? ""} hint="Empty means unknown" /><Field label="Used so far" name="used" type="number" min={0} defaultValue={set?.used ?? 0} />
          <Field label="Plan period started" type="date" name="period_start" defaultValue={set?.period_start ?? ""} /><Field label="Warn when this many are left" name="warn_at" type="number" min={0} defaultValue={set?.warn_at ?? 5} /><Field label="Extra envelopes approved until" type="date" name="overage_approved_until" defaultValue={set?.overage_approved_until ?? ""} /></div><Check name="enabled" defaultChecked={set?.enabled}>Allow sending</Check></ActionForm></Card></>}
      </div>
    </>
  );
}
