import type { Metadata } from "next";
import { refuse, requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, Field, Select } from "@/components/fields";
import { RowsEditor } from "@/components/RowsEditor";
import { Alert, Card, PageHeader, TextLink, button } from "@/components/ui";
import { linkNames, options, splitLink } from "@/lib/links";
import { DS_ROLES } from "@/lib/lists";
import { today } from "@/lib/time";
import { savePackage } from "../actions";

export const metadata: Metadata = { title: "Prepare a package" };
type T = { id: string; name: string; version: number; needs_company_signer: boolean; fields: { key: string; label: string; required?: boolean }[] };

/** Step 1 chooses the record and the documents. Step 2 fills them in; what the record already knows is filled in first. */
export default async function NewPackage({ searchParams }: { searchParams: Promise<{ link?: string; t?: string | string[]; id?: string; replaces?: string }> }) {
  const s = await requireRole("owner", "staff"), sp = await searchParams, sb = await createClient(), base = sp.id ?? sp.replaces;
  const { data: old } = base ? await sb.from("ds_envelopes").select("*, ds_documents(position, template_id, title, prefill), ds_recipients(position, name, email, role, routing, documents), ds_parts(documents, status)").eq("id", base).maybeSingle() : { data: null };
  if (base && !old) return refuse();
  // What everyone signed in an earlier, voided package stays signed, so only the rest is offered again. An amendment starts from all of it.
  const signed = sp.replaces && old?.status !== "completed" ? ((old?.ds_parts ?? []) as { documents: number[]; status: string }[]).filter((p) => p.status === "completed").flatMap((p) => p.documents) : [];
  const docs = ((old?.ds_documents ?? []) as { position: number; template_id: string; title: string; prefill: Record<string, string> }[]).filter((d) => !signed.includes(d.position)).sort((a, b) => a.position - b.position), link = old ? `${old.link_kind}:${old.link_id}` : sp.link ?? "", { kind, id } = splitLink(link);
  const { data: all } = await sb.from("ds_templates").select("id, name, version, needs_company_signer, fields").eq("active", true).order("name"), templates = (all ?? []) as T[];
  const want = sp.t ? [sp.t].flat() : docs.map((d) => d.template_id), chosen = want.map((x) => templates.find((t) => t.id === x)).filter((t): t is T => Boolean(t));
  const back = <TextLink href={sp.id ? `/signing/docusign/${sp.id}` : "/signing/docusign"}>← {sp.id ? "Package" : "DocuSign"}</TextLink>;
  if (!link || !chosen.length) {
    const lists = await Promise.all((["merchant", "lead", "application", "iso", "referral"] as const).map((k) => options(k, true)));
    return (
      <><PageHeader eyebrow={back} title="Prepare a package" description="Put everything that belongs together in one package. In the next step you choose who sees which document." />
        <Card className="max-w-2xl">{!templates.length ? <Alert tone="amber">There are no templates yet. The designated owner adds them under <TextLink href="/signing/docusign/templates">Templates and connection</TextLink>.</Alert> : <form className="space-y-4">{base && <input type="hidden" name={sp.id ? "id" : "replaces"} value={base} />}
          <Field label="For"><Select name="link" required empty="Choose…" options={lists.flat()} defaultValue={link} /></Field><fieldset><legend className="mb-2 text-sm font-medium">Documents</legend><div className="space-y-1">{templates.map((t) => <Check key={t.id} name="t" value={t.id}>{t.name} v{t.version}</Check>)}</div></fieldset><button className={button()}>Next</button></form>}</Card></>
    );
  }
  const [names, known, { data: contacts }] = await Promise.all([linkNames([{ kind, id }]), facts(), sb.from("contact_links").select("role, contacts(full_name, email)").eq("link_kind", kind).eq("link_id", id).is("effective_to", null)]);
  async function facts(): Promise<Record<string, string>> {
    if (kind === "application") { const { data: a } = await sb.from("applications").select("dba_name, ref, data").eq("id", id).maybeSingle(); return a ? { dba_name: a.dba_name, application_ref: a.ref, ...Object.fromEntries(Object.entries(a.data as Record<string, { v: string | null; s: string }>).filter(([, x]) => x.s === "known" && x.v).map(([k, x]) => [k, x.v!])) } : {}; }
    const table = { merchant: "merchants", lead: "leads", iso: "iso_partners", referral: "referral_partners" }[kind]; if (!table) return {};
    const { data: r } = await sb.from(table).select("*").eq("id", id).maybeSingle();
    return Object.fromEntries(Object.entries(r ?? {}).filter(([k, v]) => typeof v === "string" && v && !k.endsWith("id")).map(([k, v]) => [k, v as string]));
  }
  const name = names(kind, id); if (!name) return refuse();
  const people = ((contacts ?? []) as unknown as { role: string; contacts: { full_name: string; email: string | null } | null }[]).filter((c) => c.role === "signer" && c.contacts), sees = (may: (i: number) => boolean) => (chosen.length > 1 ? Object.fromEntries(chosen.map((_t, i) => [`sees${i + 1}`, may(i)])) : {}), at = chosen.map((t) => docs.find((d) => d.template_id === t.id)?.position),
    start = old ? (old.ds_recipients as { position: number; name: string; email: string; role: string; routing: number; documents: number[] | null }[]).sort((a, b) => a.position - b.position).filter((r) => !signed.length || !r.documents || at.some((p) => p && r.documents!.includes(p))).map((r) => ({ name: r.name, email: r.email, role: r.role, routing: String(r.routing), ...sees((i) => !r.documents || !at[i] || r.documents.includes(at[i])) }))
    : [...people.map((c, i) => ({ name: c.contacts!.full_name, email: c.contacts!.email ?? "", role: "signer", routing: String(i + 1), ...sees(() => true) })), ...(chosen.some((t) => t.needs_company_signer) ? [{ name: s.isOwner ? s.profile.full_name ?? "" : "", email: s.isOwner ? s.email : "", role: "company_signer", routing: String(people.length + 1), ...sees(() => true) }] : [])];
  return (
    <><PageHeader eyebrow={back} title={sp.id ? "Edit the package" : "Prepare a package"} description={`For ${name}. Never enter a tax, bank or card number here; the signer types it in DocuSign.`} />
      <Card className="max-w-4xl"><ActionForm action={savePackage.bind(null, sp.id ?? null, chosen.map((t) => t.id))} submit="Save and review" resetOnOk={false}><input type="hidden" name="link" value={link} />{sp.replaces && <input type="hidden" name="replaces_id" value={sp.replaces} />}
        <div className="grid gap-3 sm:grid-cols-2"><Field label="Subject the signer sees" name="title" required minLength={3} maxLength={100} defaultValue={old?.title ?? `${chosen.map((t) => t.name).join(", ")} for ${name}`.slice(0, 100)} /><Field label="Message (optional)" name="message" defaultValue={old?.message ?? ""} /><Field label="Expires" type="date" name="expires_on" required min={today(1)} defaultValue={sp.id ? old?.expires_on : today(30)} /><Field label="Remind every (days)" type="number" min={1} max={30} name="remind_days" defaultValue={old?.remind_days ?? 3} /><Field label="Agreement renews on (optional)" type="date" name="renews_on" defaultValue={old?.renews_on ?? ""} /></div>
        {chosen.map((t, i) => { const d = docs.find((x) => x.template_id === t.id); return <fieldset key={t.id} className="rounded-lg border border-slate-200 p-4"><legend className="px-1 text-sm font-semibold">{t.name} v{t.version}</legend><div className="grid gap-3 sm:grid-cols-2"><Field label="Title" name={`title:${i}`} defaultValue={d?.title ?? t.name} />{t.fields.map((f) => <Field key={f.key} label={`${f.label}${f.required ? " *" : ""}`} name={`d:${i}:${f.key}`} defaultValue={d?.prefill[f.key] ?? known[f.key] ?? ""} />)}</div></fieldset>; })}
        <div><h2 className="mb-2 text-sm font-semibold">Who signs, in which order</h2>{chosen.length > 1 && <p className="mb-2 text-sm text-slate-600">Tick the documents each person may see. People with different documents get separate envelopes, and each envelope counts. You see how many before anything is sent. Everyone gets the same message, so name no document in it that someone may not see.</p>}<RowsEditor name="recipients" add="Add a person" initial={start} blank={{ routing: "1", ...sees(() => true) }} columns={[{ key: "name", label: "Name", wide: true }, { key: "email", label: "E-mail", wide: true }, { key: "role", label: "Role", type: "select", options: DS_ROLES }, { key: "routing", label: "Order", type: "number" }, ...(chosen.length > 1 ? chosen.map((t, i) => ({ key: `sees${i + 1}`, label: `Sees ${t.name}`, type: "check" as const })) : [])]} /></div></ActionForm></Card></>
  );
}
