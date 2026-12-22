import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Badge, Card, PageHeader, TextLink, button, input } from "@/components/ui";
import { dateTime, words } from "@/lib/format";
import { partyOptions } from "@/lib/people";
import { saveTemplate } from "./actions";

export const metadata: Metadata = { title: "Signing" };
const envTone = (s: string) => (s === "completed" ? "green" : ["review", "pending_approval"].includes(s) ? "amber" : ["voided", "declined", "expired"].includes(s) ? "gray" : "blue");

export default async function Signing() {
  const s = await requireRole("owner", "staff");
  const sb = await createClient();
  const [{ data: envs }, { data: templates }, parties] = await Promise.all([
    sb.from("signing_envelopes").select("id, ref, title, status, signer_name, signer_legal_name, created_at, updated_at, private").order("created_at", { ascending: false }).limit(200),
    sb.from("agreement_templates").select("id, name, version, body, active, created_at").eq("active", true).order("name"), partyOptions()]);
  return (
    <>
      <PageHeader title="Signing" description="Prepare an agreement from a template, have the owner approve the exact text, and send it to be signed. Signed copies are sealed and kept in the vault." />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className="lg:col-span-2"><DataTable head={["Agreement", "Signer", "Status", "Updated"]} empty="No agreements yet" rows={(envs ?? []).map((e) => [
          <><TextLink href={`/signing/${e.id}`}>{e.title}</TextLink><Muted>{e.ref}</Muted>{e.private && <Badge tone="violet">Private</Badge>}</>, <>{e.signer_name}<Muted>{e.signer_legal_name}</Muted></>, <Badge key="s" tone={envTone(e.status)}>{words(e.status)}</Badge>, dateTime(e.updated_at)])} /></Card>
        <div className="space-y-6">
          <Card title="Prepare an agreement"><form action="/signing/new" className="space-y-3">
            <Field label="Template"><Select name="template" required empty="Choose…" options={(templates ?? []).map((t) => [t.id, `${t.name} (v${t.version})`] as const)} /></Field><Field label="Who signs"><Select name="party" required empty="Choose…" options={parties} /></Field>
            <button className={button("primary")}>Continue</button></form></Card>
          <Card title="Templates">{(templates ?? []).map((t) => <details key={t.id} className="mb-2 text-sm"><summary className="cursor-pointer font-medium">{t.name} <span className="text-slate-500">v{t.version}</span></summary>
            {s.isOwner ? <ActionForm action={saveTemplate} submit="Save new version" variant="secondary" resetOnOk={false} className="mt-2"><input type="hidden" name="name" value={t.name} /><textarea name="body" defaultValue={t.body} rows={12} aria-label={`${t.name} text`} className={input} /></ActionForm> : <p className="mt-2 whitespace-pre-wrap text-slate-600">{t.body}</p>}</details>)}
            {s.isOwner && <details className="text-sm"><summary className="cursor-pointer text-emerald-700">New template</summary><ActionForm action={saveTemplate} submit="Save template" className="mt-2"><Field label="Name" name="name" required /><Field label="Text" hint="Use {{legal_name}}, {{dba_name}}, {{signer_name}}, {{signer_email}}, {{date}}, {{split}} or your own {{field_name}}."><textarea name="body" rows={12} required className={input} /></Field></ActionForm></details>}</Card>
          <Link href="/vault" className="text-sm text-emerald-700 hover:underline">Open the document vault</Link>
        </div>
      </div>
    </>
  );
}
