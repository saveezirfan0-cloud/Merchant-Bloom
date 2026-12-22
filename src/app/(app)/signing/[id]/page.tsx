import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { ActionForm } from "@/components/ActionForm";
import { Field, Muted } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, TextLink, button } from "@/components/ui";
import { dateTime, words } from "@/lib/format";
import { demoInbox } from "@/lib/server/mailer";
import { team } from "@/lib/people";
import { approveEnvelope, editEnvelope, resolveReview, sealNow, submitEnvelope, voidEnvelope } from "../actions";

export const metadata: Metadata = { title: "Agreement" };

export default async function Envelope({ params }: { params: Promise<{ id: string }> }) {
  const s = await requireRole("owner", "staff");
  const { id } = await params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) notFound();
  const sb = await createClient();
  const { data: e } = await sb.from("signing_envelopes").select("*").eq("id", id).maybeSingle();
  if (!e) notFound();
  const [{ data: events }, people, canOpen] = await Promise.all([sb.from("signing_events").select("id, event, detail, ip, actor_id, created_at").eq("envelope_id", id).order("id", { ascending: false }), team(),
    e.vault_document_id ? sb.rpc("can_open_vault", { p_document_id: e.vault_document_id }).then((r) => Boolean(r.data)) : Promise.resolve(false)]);
  // Demo: the message the signer would have received, so the flow can be tried without real e-mail.
  let demoLink: string | null = null;
  if (demoInbox() && s.isOwner && ["sent", "viewed"].includes(e.status)) {
    const { data } = await createAdminClient().from("outbox_messages").select("body").eq("kind", "signing_link").eq("to_email", e.signer_email).gte("created_at", e.approved_at).order("id", { ascending: false }).limit(1).maybeSingle();
    demoLink = /\/sign\/[\w-]+/.exec(data?.body ?? "")?.[0] ?? null;
  }
  const editable = ["draft", "pending_approval"].includes(e.status), open = ["sent", "viewed", "review", "draft", "pending_approval"].includes(e.status);
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/signing">Signing</TextLink>} title={e.title} description={`${e.ref} · template version ${e.template_version} · for ${e.signer_legal_name}`}
        actions={<><Badge tone={e.status === "completed" ? "green" : e.status === "review" ? "amber" : "blue"}>{words(e.status)}</Badge>{canOpen && <a href={`/api/vault/${e.vault_document_id}`} className={button("primary")}>Download signed PDF</a>}</>} />
      {demoLink && <Alert tone="blue" title="Demo mode: no e-mail was sent"><a href={demoLink} target="_blank" rel="noreferrer" className="font-medium underline">Open the signer&apos;s link</a> to see what {e.signer_name} would see.</Alert>}
      {e.status === "review" && <Alert tone="amber" title="The signer's details do not match">{e.review_reason}</Alert>}
      <div className="mt-4 grid gap-6 lg:grid-cols-3">
        <Card title="Agreement text" className="lg:col-span-2"><p className="whitespace-pre-wrap text-sm leading-6 text-slate-800">{e.body}</p></Card>
        <div className="space-y-6">
          {e.status === "draft" && <Card title="Ready?"><ActionForm action={submitEnvelope.bind(null, id)} submit="Send to the owner for approval" /></Card>}
          {e.status === "pending_approval" && (s.isOwner ? <Card title="Approve and send" description={`You are approving the text shown here. It goes to ${e.signer_email}.`}><ActionForm action={approveEnvelope.bind(null, id, e.body_sha256)} submit="Approve and send"><Field label="Link works for (days)" type="number" name="days" min={1} max={60} defaultValue={14} /></ActionForm></Card> : <Card title="Waiting for the owner"><p className="text-sm text-slate-600">Only the owner can approve and send.</p></Card>)}
          {e.status === "review" && s.isOwner && <Card title="Check the signer" description="Accept only after confirming who signed."><ActionForm action={resolveReview.bind(null, id)} submit={null}><Field label="How did you confirm it?" name="note" required minLength={3} /><div className="flex gap-2"><button name="decision" value="approve" className={button("primary")}>Accept</button><button name="decision" value="reject" className={button("secondary")}>Reject</button></div></ActionForm></Card>}
          {e.status === "signed" && s.isOwner && <Card title="Not sealed yet" description="The signature is saved, but the final PDF is not in the vault."><ActionForm action={sealNow.bind(null, id)} submit="Seal now" /></Card>}
          <Card title="Signer"><dl className="space-y-1 text-sm"><div>{e.signed_name ?? e.signer_name}</div><Muted>{e.signer_email}</Muted>{e.signed_at && <Muted>Signed {dateTime(e.signed_at)}, {e.signature_kind}, from {e.signed_ip}</Muted>}{e.expires_at && !e.signed_at && <Muted>Link expires {dateTime(e.expires_at)}</Muted>}{e.pdf_sha256 && <Muted><span className="break-all">PDF fingerprint {e.pdf_sha256}</span></Muted>}</dl></Card>
          {editable && <Card title="Change details"><ActionForm action={editEnvelope.bind(null, id)} submit="Save" variant="secondary" resetOnOk={false}>{Object.entries(e.fields as Record<string, string>).map(([k, v]) => <Field key={k} label={words(k)} name={`f_${k}`} defaultValue={v} />)}</ActionForm></Card>}
          {open && (editable || s.isOwner) && <Card title="Void"><ActionForm action={voidEnvelope.bind(null, id)} submit="Void agreement" variant="danger"><Field label="Reason" name="reason" required /></ActionForm></Card>}
          <Card title="Record"><ul className="space-y-2 text-sm">{(events ?? []).map((v) => <li key={v.id}><span className="text-slate-900">{words(v.event)}</span>{v.detail && <span className="text-slate-500">: {v.detail}</span>}<Muted>{dateTime(v.created_at)} · {v.actor_id ? people.name(v.actor_id) : "Signer"}{v.ip && ` · ${v.ip}`}</Muted></li>)}</ul></Card>
        </div>
      </div>
    </>
  );
}
