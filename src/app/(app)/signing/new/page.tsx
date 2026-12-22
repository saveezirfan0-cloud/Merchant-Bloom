import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Field, Select } from "@/components/fields";
import { Alert, Card, PageHeader, TextLink, button } from "@/components/ui";
import { words } from "@/lib/format";
import { parseParty } from "@/lib/party";
import { createEnvelope } from "../actions";

export const metadata: Metadata = { title: "Prepare agreement" };

export default async function NewEnvelope({ searchParams }: { searchParams: Promise<{ template?: string; party?: string }> }) {
  await requireRole("owner", "staff");
  const sp = await searchParams; const p = parseParty(sp.party); const sb = await createClient();
  const back = <TextLink href="/signing">Signing</TextLink>;
  if (!p) return <><PageHeader eyebrow={back} title="Prepare an agreement" /><Alert tone="amber">Choose who signs on the Signing page.</Alert></>;
  if (!sp.template) {
    const { data } = await sb.from("agreement_templates").select("id, name, version").eq("active", true).order("name");
    return <><PageHeader eyebrow={back} title="Choose a template" /><Card className="max-w-md"><form className="space-y-3"><input type="hidden" name="party" value={sp.party} /><Field label="Template"><Select name="template" required options={(data ?? []).map((t) => [t.id, `${t.name} (v${t.version})`] as const)} /></Field><button className={button("primary")}>Continue</button></form></Card></>;
  }
  const [{ data: t }, { data: pre, error }] = await Promise.all([sb.from("agreement_templates").select("id, name, version, body").eq("id", sp.template).maybeSingle(),
    sb.rpc("envelope_prefill", { p_lead_id: p.lead_id, p_merchant_id: p.merchant_id, p_payee_kind: p.payee_kind, p_payee_id: p.payee_id })]);
  if (!t || error) return <><PageHeader eyebrow={back} title="Prepare an agreement" /><Alert tone="red">{error?.message ?? "Template not found."}</Alert></>;
  const values = pre as Record<string, string>;
  const fields = [...new Set(["signer_name", "legal_name", "signer_email", ...[...t.body.matchAll(/\{\{([a-z_]+)\}\}/g)].map((m) => m[1] as string)])];
  return (
    <>
      <PageHeader eyebrow={back} title={t.name} description={`Version ${t.version}, for ${values.dba_name}. Check the details taken from the record.`} />
      <div className="grid gap-6 lg:grid-cols-2">
        <Card title="Details"><ActionForm action={createEnvelope.bind(null, t.id, sp.party!)} submit="Create draft" resetOnOk={false}>{fields.map((f) => <Field key={f} label={words(f)} name={`f_${f}`} defaultValue={values[f] ?? ""} required type={f === "signer_email" ? "email" : "text"} />)}</ActionForm></Card>
        <Card title="Template"><p className="max-h-[32rem] overflow-y-auto whitespace-pre-wrap text-sm text-slate-700">{t.body}</p></Card>
      </div>
    </>
  );
}
