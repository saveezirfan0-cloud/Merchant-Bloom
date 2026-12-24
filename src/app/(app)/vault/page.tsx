import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, button, input } from "@/components/ui";
import { dateOnly, dateTime } from "@/lib/format";
import { partyOptions, team } from "@/lib/people";
import { today } from "@/lib/time";
import { vaultReady } from "@/lib/server/crypto";
import { purgeDocument, reviewDocument, setReviewer, uploadDocument } from "./actions";

export const metadata: Metadata = { title: "Vault" };
const KIND: Record<string, string> = { agreement: "Signed agreement", id: "Identity document", w9: "W-9", bank_proof: "Bank proof", other: "Other" };

export default async function Vault({ searchParams }: { searchParams: Promise<{ party?: string }> }) {
  const s = await requireRole("owner", "staff");
  const { party } = await searchParams; const sb = await createClient();
  const [{ data }, { data: reviewers }, { data: log }, parties, people] = await Promise.all([
    sb.from("vault_documents").select("id, ref, kind, status, lead_id, merchant_id, payee_kind, payee_id, expires_on, private, created_at, retain_until, purged_at, reviewed_by").order("created_at", { ascending: false }).limit(300),
    s.isOwner ? sb.from("vault_reviewers").select("profile_id") : sb.from("vault_reviewers").select("profile_id").limit(0),
    s.isOwner ? sb.from("vault_access_log").select("id, document_id, actor_id, allowed, created_at").order("id", { ascending: false }).limit(20) : Promise.resolve({ data: [] }), partyOptions(), team()]);
  // Same rule as can_open_vault(); the download route checks again in the database.
  const mine = s.isOwner || Boolean((await sb.rpc("can_open_vault", { p_document_id: (data ?? []).find((d) => !d.purged_at && !d.private)?.id ?? null })).data);
  const can = (d: { private: boolean }) => mine && (!d.private || s.isPrivateOwner);
  const who = new Map<string, string>(parties); const t0 = today();
  const nameOf = (d: { lead_id: string | null; merchant_id: string | null; payee_kind: string | null; payee_id: string | null }) => who.get(d.lead_id ? `lead:${d.lead_id}` : d.merchant_id ? `merchant:${d.merchant_id}` : `${d.payee_kind}:${d.payee_id}`) ?? "Converted lead";
  return (
    <>
      <PageHeader title="Document vault" description="Files are encrypted before they are stored. Only the owner and the reviewers the owner names can open them, and every attempt is recorded." />
      {!vaultReady() && <Alert tone="amber" title="Encryption key missing">Uploads and signing stay off until VAULT_ENCRYPTION_KEY is set on the server.</Alert>}
      <div className="mt-4 grid gap-6 lg:grid-cols-3">
        <Card padded={false} className="lg:col-span-2"><DataTable head={["Document", "Belongs to", "Status", "Keep until", ""]} empty="No documents yet" rowKeys={(data ?? []).map((d) => d.id)} rows={(data ?? []).map((d) => [
          <>{KIND[d.kind]}<Muted>{d.ref} · {dateTime(d.created_at)}</Muted>{d.private && <Badge tone="violet">Private</Badge>}</>, nameOf(d),
          <>{d.purged_at ? <Badge>removed</Badge> : <Badge tone={d.status === "verified" ? "green" : d.status === "rejected" ? "red" : "amber"}>{d.status}</Badge>}{d.expires_on && <Muted>{d.expires_on < t0 ? "expired" : "valid until"} {dateOnly(d.expires_on)}</Muted>}</>, dateOnly(d.retain_until),
          d.purged_at ? null : can(d) ? <div key="a" className="space-y-2"><a href={`/api/vault/${d.id}`} className={button("secondary", "px-2 py-1 text-xs")}>Open</a>
            {d.status === "pending" && <ActionForm action={reviewDocument.bind(null, d.id)} submit={null} inline><button name="decision" value="verify" className={button("primary", "px-2 py-1 text-xs")}>Verify</button><button name="decision" value="reject" className={button("ghost", "px-2 py-1 text-xs")}>Reject</button></ActionForm>}
            {s.isOwner && <details className="text-xs"><summary className="cursor-pointer text-slate-500">Remove file</summary><ActionForm action={purgeDocument.bind(null, d.id)} submit="Remove" variant="danger" confirm="The file cannot be brought back. Continue?"><input name="reason" required minLength={5} placeholder="Reason" aria-label="Reason" className={input} /></ActionForm></details>}</div> : <Muted>No access to open</Muted>])} /></Card>
        <div className="space-y-6">
          <Card title="Add a document" description="PDF, PNG or JPEG, up to 4 MB."><ActionForm action={uploadDocument} submit="Encrypt and store">
            <Field label="Belongs to"><Select name="party" options={parties} empty="Choose…" required defaultValue={party} /></Field><Field label="Kind"><Select name="kind" options={[["id", "Identity document"], ["w9", "W-9"], ["bank_proof", "Bank proof"], ["other", "Other"]]} /></Field>
            <Field label="File"><input type="file" name="file" required accept="application/pdf,image/png,image/jpeg" className="block w-full text-sm" /></Field><Field label="Valid until" type="date" name="expires_on" /></ActionForm></Card>
          {s.isOwner && <Card title="Who can open files" description="Besides the owner."><ul className="mb-3 space-y-2 text-sm">{(reviewers ?? []).map((r) => <li key={r.profile_id} className="flex items-center justify-between">{people.name(r.profile_id)}<ActionForm action={setReviewer} submit={null}><input type="hidden" name="profile_id" value={r.profile_id} /><button name="decision" value="remove" className={button("ghost", "px-2 py-1 text-xs")}>Remove</button></ActionForm></li>)}{!reviewers?.length && <li className="text-slate-500">Nobody else</li>}</ul>
            <ActionForm action={setReviewer} submit="Allow" variant="secondary" inline><Select name="profile_id" options={people.options} ariaLabel="Person" className="w-44" /></ActionForm></Card>}
          {s.isOwner && <Card title="Recent attempts"><ul className="space-y-1.5 text-sm">{(log ?? []).map((l) => <li key={l.id}>{people.name(l.actor_id)} <Badge tone={l.allowed ? "green" : "red"}>{l.allowed ? "opened" : "refused"}</Badge> {(data ?? []).find((d) => d.id === l.document_id)?.ref}<Muted>{dateTime(l.created_at)}</Muted></li>)}{!log?.length && <li className="text-slate-500">None yet</li>}</ul></Card>}
        </div>
      </div>
    </>
  );
}
