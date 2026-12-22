import type { Metadata } from "next";
import Link from "next/link";
import { refuse, requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, TextLink, button } from "@/components/ui";
import { dateOnly, dateTime, words } from "@/lib/format";
import { can, linkHref, linkNames } from "@/lib/links";
import { DS_ROLES, dsTone } from "@/lib/lists";
import { team } from "@/lib/people";
import { docusignReady } from "@/lib/server/docusign";
import { approvePackage, changeSent, sendPackage, submitPackage } from "../actions";

export const metadata: Metadata = { title: "Signature package" };

export default async function Package({ params }: { params: Promise<{ id: string }> }) {
  const s = await requireRole("owner", "staff"), { id } = await params, sb = await createClient();
  const { data: e } = /^[0-9a-f-]{36}$/.test(id) ? await sb.from("ds_envelopes").select("*").eq("id", id).maybeSingle() : { data: null };
  if (!e) return refuse();
  const editable = ["draft", "pending_approval", "ready"].includes(e.status), pending = ["sent", "viewed", "partly_signed", "undelivered"].includes(e.status);
  const [{ data: docs }, { data: to }, { data: events }, { data: problems }, { data: hash }, { data: set }, people, names, [edit, send]] = await Promise.all([sb.from("ds_documents").select("*, ds_templates(name, version, fields, sensitive), vault_documents(ref)").eq("envelope_id", id).order("position"), sb.from("ds_recipients").select("*").eq("envelope_id", id).order("routing").order("position"), sb.from("ds_events").select("*").eq("envelope_id", id).order("happened_at", { ascending: false }),
    editable ? sb.rpc("ds_problems", { p_id: id }) : Promise.resolve({ data: [] }), sb.rpc("ds_hash", { p_id: id }), sb.from("ds_settings").select("enabled, allowance, used, environment").maybeSingle(), team(), linkNames([{ kind: e.link_kind, id: e.link_id }]), can("documents", "edit", "send")]);
  const wrong = (problems ?? []) as string[], href = linkHref(e.link_kind, e.link_id);
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/signing/docusign">← DocuSign</TextLink>} title={e.title} description={<>{e.ref} · for {href ? <TextLink href={href}>{names(e.link_kind, e.link_id) ?? "record"}</TextLink> : "record"} <Badge tone={dsTone(e.status)}>{words(e.status)}</Badge>{e.environment === "sandbox" && <> <Badge>test account</Badge></>}{e.sensitive && <> <Badge tone="violet">needs approval</Badge></>}</>}
        actions={<>{editable && edit && <Link href={`/signing/docusign/new?id=${id}`} className={button("secondary")}>Edit</Link>}{["declined", "voided", "expired", "completed"].includes(e.status) && edit && <Link href={`/signing/docusign/new?replaces=${id}`} className={button("secondary")}>{e.status === "completed" ? "Prepare an amendment" : "Prepare a corrected one"}</Link>}</>} />
      {e.status_note && <div className="mb-6"><Alert tone="amber">{e.status_note}</Alert></div>}
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          <Card title="What will be signed" description={`Expires ${dateOnly(e.expires_on)}, reminder every ${e.remind_days} days.${e.message ? ` Message: “${e.message}”` : ""}`}><div className="space-y-5">{(docs ?? []).map((d) => { const t = d.ds_templates as unknown as { name: string; version: number; fields: { key: string; label: string }[] } | null, p = d.prefill as Record<string, string>; return <section key={d.id}><h3 className="text-sm font-semibold">{d.position}. {d.title} <span className="font-normal text-slate-500">{t ? `${t.name} v${t.version}` : ""}</span>{d.vault_document_id && <> <Badge tone="green">{(d.vault_documents as unknown as { ref: string } | null)?.ref ?? "filed"}</Badge></>}</h3>
            <dl className="mt-2 grid gap-x-6 gap-y-1 text-sm sm:grid-cols-2">{(t?.fields ?? []).map((f) => <div key={f.key} className="flex justify-between gap-3 border-b border-slate-100 py-1"><dt className="text-slate-500">{f.label}</dt><dd className="text-right font-medium">{p[f.key] || <span className="font-normal text-slate-500">signer fills in</span>}</dd></div>)}</dl></section>; })}</div></Card>
          <Card title="Signers" padded={false}><DataTable head={["Order", "Person", "Role", "Status"]} rows={(to ?? []).map((r) => [r.routing, <div key="p">{r.name}<Muted>{r.email}</Muted></div>, DS_ROLES.find((x) => x[0] === r.role)?.[1], <div key="s"><Badge tone={r.status === "signed" ? "green" : ["declined", "undelivered"].includes(r.status) ? "red" : "gray"}>{r.status ? words(r.status) : "waiting"}</Badge><Muted>{r.status_at ? dateTime(r.status_at) : ""}</Muted></div>])} /></Card>
          <Card title="History"><ol className="space-y-2 text-sm">{(events ?? []).map((x) => <li key={x.id}><b>{words(x.event)}</b> <span className="text-xs text-slate-500">{dateTime(x.happened_at)}{x.actor ? ` · ${people.name(x.actor)}` : ""}{x.recipient ? ` · ${x.recipient}` : ""}{!x.applied && !x.actor ? " · no change" : ""}</span>{x.detail && <Muted>{x.detail}</Muted>}</li>)}<li className="text-slate-500">Prepared by {people.name(e.created_by)}, {dateTime(e.created_at)}</li></ol></Card>
        </div>
        <div className="space-y-6">
          {editable && <Card title="Next step">
            {wrong.length ? <Alert tone="red" title="To fix first"><ul className="list-disc pl-4">{wrong.map((w) => <li key={w}>{w}</li>)}</ul></Alert> : <>
              {e.status === "draft" && edit && <ActionForm action={submitPackage.bind(null, id)} submit={e.sensitive ? "Ask for approval" : "Mark ready to send"} />}
              {e.status === "pending_approval" && (s.isPrivateOwner ? <ActionForm action={approvePackage.bind(null, id, hash as string)} submit="Approve exactly this package" /> : <p className="text-sm">Waiting for the designated owner, signed in with two steps.</p>)}
              {e.status === "ready" && (send ? <ActionForm action={sendPackage.bind(null, id, hash as string)} submit="Send for signature" confirm={`Send to ${(to ?? []).map((r) => r.email).join(", ")}?`}>{set?.allowance == null && s.isOwner && <Check name="accept_unknown">The envelopes left are unknown; I accept a possible charge</Check>}{(!docusignReady() || !set?.enabled) && <Alert tone="amber">DocuSign is not connected, so this will not go out.</Alert>}</ActionForm> : <p className="text-sm">Ready. Someone with permission to send has to send it.</p>)}
              {e.approved_at && <Muted>Approved by {people.name(e.approved_by)}, {dateTime(e.approved_at)}</Muted>}</>}</Card>}
          {e.status === "sending" && <Alert tone="amber" title="Checking">DocuSign has not confirmed this send yet. It is checked every five minutes and is not sent twice.</Alert>}
          {pending && send && <Card title="While you wait"><ActionForm action={changeSent.bind(null, id)} submit="Send the e-mail again" variant="secondary"><input type="hidden" name="action" value="resend" /></ActionForm>{s.isPrivateOwner && <ActionForm action={changeSent.bind(null, id)} submit="Void" variant="danger" className="mt-5 border-t border-slate-100 pt-5" confirm="Void this package? Nobody can sign it afterwards."><input type="hidden" name="action" value="void" /><Field label="Reason, shown to the signers" name="reason" required minLength={5} /></ActionForm>}</Card>}
          {e.status === "completed" && <Card title="Signed copy"><p className="text-sm">{e.filing === "filed" ? "Every document and the certificate are in the vault." : e.filing === "failed" ? "Filing failed. It is tried again every five minutes." : "Being filed. Until then the agreement does not count as on file."}</p>{e.completed_at && <Muted>Completed {dateTime(e.completed_at)}</Muted>}</Card>}
          {e.replaces_id && <Card title="Follows"><TextLink href={`/signing/docusign/${e.replaces_id}`}>The earlier package</TextLink></Card>}
        </div>
      </div>
    </>
  );
}
