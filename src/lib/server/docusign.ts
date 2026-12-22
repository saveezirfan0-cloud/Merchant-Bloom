import "server-only";
import { createHmac, createSign, timingSafeEqual } from "node:crypto";
import type { SupabaseClient } from "@supabase/supabase-js";
import { encryptBlob, sha256, sniff } from "./crypto";

/**
 * DocuSign eSignature for the company-owned account. Everything is optional: without these variables nothing is sent.
 * The person never holds a DocuSign token. The server signs in with the integration key (JWT) and checks the account on every call.
 * The database decides who may send what (ds_begin_send); this file only carries it out.
 */
type Fetcher = typeof fetch;
export type DsPayload = {
  id: string; ref: string; title: string; message: string | null; expires_on: string; remind_days: number; environment: string; account_ref: string; external_id: string | null; status: string;
  link_kind: string; link_id: string; send_started_at: string | null; sent_by: string | null; private: boolean;
  documents: { position: number; title: string; external_id: string; prefill: Record<string, string>; fields: { key: string }[]; kind: string }[];
  recipients: { position: number; name: string; email: string; role: string; routing: number }[];
};
const HOSTS = { sandbox: { auth: "account-d.docusign.com", suffix: ".docusign.net" }, production: { auth: "account.docusign.com", suffix: ".docusign.net" } } as const;
export const docusignReady = () => Boolean(process.env.DOCUSIGN_INTEGRATION_KEY && process.env.DOCUSIGN_USER_ID && process.env.DOCUSIGN_PRIVATE_KEY && process.env.DOCUSIGN_BASE_URL);

export class DocusignError extends Error {
  /** certain: DocuSign answered and refused, so nothing was created. */
  constructor(message: string, readonly certain: boolean, readonly status = 0) { super(message); }
}
const b64 = (v: string | Buffer) => Buffer.from(v).toString("base64url");
let cached: { token: string; until: number; env: string } | null = null;

async function accessToken(environment: "sandbox" | "production", f: Fetcher): Promise<string> {
  if (cached && cached.env === environment && cached.until > Date.now() + 60_000) return cached.token;
  const host = HOSTS[environment].auth, now = Math.floor(Date.now() / 1000);
  const body = `${b64(JSON.stringify({ alg: "RS256", typ: "JWT" }))}.${b64(JSON.stringify({ iss: process.env.DOCUSIGN_INTEGRATION_KEY, sub: process.env.DOCUSIGN_USER_ID, aud: host, iat: now, exp: now + 3600, scope: "signature impersonation" }))}`;
  const signature = createSign("RSA-SHA256").update(body).sign((process.env.DOCUSIGN_PRIVATE_KEY ?? "").replaceAll("\\n", "\n")).toString("base64url");
  let r: Response;
  try {
    r = await f(`https://${host}/oauth/token`, { method: "POST", signal: AbortSignal.timeout(10_000), headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: `${body}.${signature}` }) });
  } catch { throw new DocusignError("DocuSign sign-in could not be reached.", true); }
  if (!r.ok) throw new DocusignError(`DocuSign refused the sign-in (${r.status}).`, true, r.status);
  const j = (await r.json()) as { access_token: string; expires_in: number };
  cached = { token: j.access_token, until: Date.now() + j.expires_in * 1000, env: environment };
  return j.access_token;
}
export const forgetToken = () => { cached = null; };

export function docusign(environment: string, account: string, f: Fetcher = fetch) {
  const env = environment === "production" ? "production" : "sandbox";
  const base = new URL(process.env.DOCUSIGN_BASE_URL ?? "");
  // A test key can never reach the live account, and the token goes to DocuSign only.
  if (base.protocol !== "https:" || !base.hostname.endsWith(HOSTS[env].suffix) || (env === "sandbox") !== (base.hostname === "demo.docusign.net")) throw new DocusignError("The DocuSign address does not match the selected environment.", true);
  const call = async (path: string, init: RequestInit = {}): Promise<Response> => {
    const token = await accessToken(env, f);
    let r: Response;
    try { r = await f(`${base.origin}/restapi/v2.1/accounts/${encodeURIComponent(account)}${path}`, { ...init, redirect: "error", cache: "no-store", signal: AbortSignal.timeout(25_000), headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json", ...init.headers } }); }
    catch { throw new DocusignError("DocuSign did not answer.", false); }
    if (!r.ok) {
      const j = (await r.json().catch(() => ({}))) as { errorCode?: string };
      throw new DocusignError(`DocuSign answered ${r.status}${j.errorCode ? `, ${j.errorCode}` : ""}.`, r.status >= 400 && r.status < 500 && r.status !== 408, r.status);
    }
    return r;
  };
  return {
    async create(e: DsPayload): Promise<string> { return ((await (await call("/envelopes", { method: "POST", body: JSON.stringify(envelopeBody(e)) })).json()) as { envelopeId: string }).envelopeId; },
    /** Finds an envelope by our own id after an unclear answer. */
    async find(id: string): Promise<string | null> { const j = (await (await call(`/envelopes?transaction_ids=${encodeURIComponent(id)}`)).json()) as { envelopes?: { envelopeId: string }[] }; return j.envelopes?.[0]?.envelopeId ?? null; },
    async read(externalId: string) { return (await (await call(`/envelopes/${encodeURIComponent(externalId)}?include=recipients`)).json()) as DsEnvelope; },
    async documents(externalId: string) { return ((await (await call(`/envelopes/${encodeURIComponent(externalId)}/documents`)).json()) as { envelopeDocuments?: { documentId: string; type: string; order?: string }[] }).envelopeDocuments ?? []; },
    async download(externalId: string, documentId: string) { return Buffer.from(await (await call(`/envelopes/${encodeURIComponent(externalId)}/documents/${encodeURIComponent(documentId)}`, { headers: { Accept: "application/pdf" } })).arrayBuffer()); },
    async resend(externalId: string) { await call(`/envelopes/${encodeURIComponent(externalId)}?resend_envelope=true`, { method: "PUT", body: "{}" }); },
    async void(externalId: string, reason: string) { await call(`/envelopes/${encodeURIComponent(externalId)}`, { method: "PUT", body: JSON.stringify({ status: "voided", voidedReason: reason.slice(0, 200) }) }); },
  };
}

/** Role names in the DocuSign templates: "Signer 1", "Signer 2", "Guarantor 1", "Company 1", "Copy 1", in the order of the package. */
const ROLE: Record<string, string> = { signer: "Signer", guarantor: "Guarantor", company_signer: "Company", copy: "Copy" };
export function envelopeBody(e: DsPayload) {
  const count: Record<string, number> = {};
  const people = [...e.recipients].sort((a, b) => a.position - b.position).map((r) => { count[r.role] = (count[r.role] ?? 0) + 1; return { ...r, roleName: `${ROLE[r.role]} ${count[r.role]}` }; });
  const person = (r: (typeof people)[number]) => ({ recipientId: String(r.position), routingOrder: String(r.routing), name: r.name, email: r.email, roleName: r.roleName });
  const days = Math.max(1, Math.round((Date.parse(`${e.expires_on}T00:00:00Z`) - Date.now()) / 86_400_000));
  return {
    transactionId: e.id, emailSubject: e.title.slice(0, 100), emailBlurb: e.message ?? "", status: "sent",
    customFields: { textCustomFields: [{ name: "crm_ref", value: e.ref, show: "false" }] },
    notification: { useAccountDefaults: "false", reminders: { reminderEnabled: "true", reminderDelay: String(e.remind_days), reminderFrequency: String(e.remind_days) }, expirations: { expireEnabled: "true", expireAfter: String(days), expireWarn: String(Math.min(3, days - 1)) } },
    compositeTemplates: e.documents.map((d) => ({
      serverTemplates: [{ sequence: "1", templateId: d.external_id }],
      inlineTemplates: [{ sequence: "2", recipients: {
        signers: people.filter((r) => r.role !== "copy").map((r) => ({ ...person(r), ...(r.position === people.find((x) => x.role === "signer")?.position ? { tabs: { textTabs: d.fields.filter((f) => d.prefill[f.key]).map((f) => ({ tabLabel: f.key, value: d.prefill[f.key], locked: "true" })) } } : {}) })),
        carbonCopies: people.filter((r) => r.role === "copy").map(person) } }],
    })),
  };
}

type DsPerson = { recipientId: string; status: string; signedDateTime?: string; deliveredDateTime?: string; declinedDateTime?: string; declinedReason?: string };
export type DsEnvelope = { status: string; statusChangedDateTime?: string; voidedReason?: string; recipients?: { signers?: DsPerson[]; carbonCopies?: DsPerson[] } };
const EVENTS: Record<string, string> = { sent: "sent", delivered: "delivered", completed: "completed", declined: "declined", voided: "voided", autoresponded: "undelivered", "delivery-failed": "undelivered", signed: "signed" };

/** Any one of the configured keys may match, so keys can be replaced without a gap. */
export function validSignature(raw: string, given: (string | null)[]) {
  const keys = (process.env.DOCUSIGN_CONNECT_KEYS ?? "").split(",").map((k) => k.trim()).filter((k) => k.length >= 16);
  return keys.some((k) => { const want = createHmac("sha256", k).update(raw, "utf8").digest(); return given.some((g) => { const got = Buffer.from(g ?? "", "base64"); return got.length === want.length && timingSafeEqual(got, want); }); });
}

export type ConnectMessage = { event?: string; generatedDateTime?: string; data?: { accountId?: string; envelopeId?: string; recipientId?: string; envelopeSummary?: { voidedReason?: string } } };
export async function receive(admin: SupabaseClient, m: ConnectMessage): Promise<string> {
  const [scope, what] = [m.event?.split("-")[0], m.event?.slice((m.event ?? "").indexOf("-") + 1) ?? ""];
  const event = scope === "recipient" && what === "completed" ? "signed" : EVENTS[what];
  if (!event || !m.data?.envelopeId || !m.data.accountId || !["envelope", "recipient"].includes(scope ?? "")) return "ignored";
  const { data: s } = await admin.from("ds_settings").select("environment").single();
  let email: string | null = null;
  if (scope === "recipient") {
    const { data: e } = await admin.from("ds_envelopes").select("id, ds_recipients(position, email)").eq("external_id", m.data.envelopeId).maybeSingle();
    email = (e?.ds_recipients as { position: number; email: string }[] | undefined)?.find((r) => String(r.position) === m.data?.recipientId)?.email ?? null;
    if (e && !email) return "unknown_recipient";
  }
  return record(admin, m.data.envelopeId, m.data.accountId, s?.environment ?? "sandbox", `${m.event}:${m.data.recipientId ?? ""}:${m.generatedDateTime ?? ""}`, event, m.generatedDateTime, email, m.data.envelopeSummary?.voidedReason);
}
async function record(admin: SupabaseClient, external: string, account: string, environment: string, key: string, event: string, at?: string, email: string | null = null, detail: string | null = null) {
  const { data, error } = await admin.rpc("ds_event", { p_external: external, p_account: account, p_environment: environment, p_key: key.slice(0, 200), p_event: event, p_at: at && !Number.isNaN(Date.parse(at)) ? at : new Date().toISOString(), p_recipient: email, p_detail: detail ?? null });
  if (error) throw new Error(error.message);
  return data as string;
}

const payload = async (admin: SupabaseClient, id: string) => { const { data, error } = await admin.rpc("ds_payload", { p_id: id }); if (error || !data) throw new Error("Envelope not found."); return data as DsPayload; };
const settle = async (admin: SupabaseClient, id: string, external: string | null, error: string | null, certain: boolean) => { const r = await admin.rpc("ds_sent", { p_id: id, p_external: external, p_error: error, p_certain: certain }); if (r.error) throw new Error(r.error.message); };

/** Runs after ds_begin_send reserved the one send. */
export async function sendEnvelope(admin: SupabaseClient, id: string, f: Fetcher = fetch): Promise<{ ok: boolean; message: string }> {
  const e = await payload(admin, id);
  if (e.status !== "sending" || e.external_id) return { ok: true, message: "Already sent." };
  try {
    if (!docusignReady()) throw new DocusignError("The DocuSign keys are missing on the server.", true);
    await settle(admin, id, await docusign(e.environment, e.account_ref, f).create(e), null, true);
    return { ok: true, message: "Sent for signature." };
  } catch (x) {
    const certain = x instanceof DocusignError && x.certain, text = x instanceof Error ? x.message : "failed";
    await settle(admin, id, null, text, certain);
    return { ok: false, message: certain ? `${text} Nothing was sent.` : `${text} We check whether it went out before anything is sent again.` };
  }
}

/** Fetches every signed document and the certificate, checks them, and stores them encrypted. Only then is the agreement filed. */
export async function fileEnvelope(admin: SupabaseClient, id: string, f: Fetcher = fetch) {
  const e = await payload(admin, id);
  try {
    const ds = docusign(e.environment, e.account_ref, f), list = await ds.documents(e.external_id!);
    const docs = list.filter((d) => d.type === "content").sort((a, b) => Number(a.order ?? a.documentId) - Number(b.order ?? b.documentId));
    if (docs.length !== e.documents.length) throw new Error(`Expected ${e.documents.length} signed document(s), DocuSign has ${docs.length}. Each template must hold exactly one document.`);
    const parts = [...docs.map((d, i) => ({ part: "document", position: i + 1, id: d.documentId })), { part: "certificate", position: 0, id: "certificate" }];
    const files = await Promise.all(parts.map(async (p) => { const data = await ds.download(e.external_id!, p.id); if (sniff(data) !== "application/pdf" || data.length < 100) throw new Error(`The ${p.part} is not a complete PDF.`); return { ...p, data, hash: sha256(data) }; }));
    let link: Record<string, string | null> = e.link_kind === "merchant" ? { merchant_id: e.link_id } : e.link_kind === "lead" ? { lead_id: e.link_id } : { payee_kind: e.link_kind, payee_id: e.link_id };
    if (e.link_kind === "application") { const { data: a } = await admin.from("applications").select("merchant_id, lead_id").eq("id", e.link_id).single(); link = a?.merchant_id ? { merchant_id: a.merchant_id } : { lead_id: a?.lead_id ?? null }; }
    const stored = [];
    for (const p of files) {
      // A retry after a half-finished run finds the file already there and does not store it twice.
      const name = `${e.ref}-${p.part === "certificate" ? "certificate" : p.position}.pdf`;
      const { data: seen } = await admin.from("vault_documents").select("id").eq("sha256", p.hash).eq("file_name", name).is("purged_at", null).limit(1);
      let doc = seen?.[0]?.id as string | undefined;
      if (!doc) { const r = await admin.rpc("store_vault_document", { p_actor: e.sent_by, p_doc: { ...link, kind: "other", file_name: name, mime: "application/pdf", size_bytes: p.data.length, sha256: p.hash }, p_blob: encryptBlob(p.data) }); if (r.error) throw new Error(r.error.message); doc = r.data as string; }
      stored.push({ part: p.part, position: p.position, vault_document_id: doc, sha256: p.hash });
    }
    const r = await admin.rpc("ds_filed", { p_id: id, p_documents: stored });
    if (r.error) throw new Error(r.error.message);
    return true;
  } catch (x) { await admin.rpc("ds_filed", { p_id: id, p_documents: null, p_error: x instanceof Error ? x.message : "failed" }); return false; }
}

/** Every five minutes: settle unclear sends and file what is complete. Once an hour: ask DocuSign about anything still open, in case a message was lost. */
export async function syncDocusign(admin: SupabaseClient, f: Fetcher = fetch, now = new Date()) {
  if (!docusignReady()) return { skipped: "not configured" };
  let settled = 0, filed = 0, checked = 0; const errors: string[] = [];
  const { data: unclear } = await admin.from("ds_envelopes").select("id, send_started_at").eq("status", "sending").lt("send_started_at", new Date(now.getTime() - 120_000).toISOString()).limit(20);
  for (const u of unclear ?? []) try {
    const e = await payload(admin, u.id), found = await docusign(e.environment, e.account_ref, f).find(e.id);
    // Still nothing after 15 minutes means it never arrived, so it may be sent again.
    if (found) { await settle(admin, u.id, found, null, true); settled++; } else if (now.getTime() - Date.parse(u.send_started_at) > 900_000) { await settle(admin, u.id, null, "DocuSign has no record of this send.", true); settled++; }
  } catch (x) { errors.push(x instanceof Error ? x.message : "failed"); }
  if (now.getUTCMinutes() < 5) {
    const { data: open } = await admin.from("ds_envelopes").select("id, external_id, ds_recipients(position, email)").in("status", ["sent", "viewed", "partly_signed", "undelivered"]).limit(100);
    for (const o of open ?? []) try {
      const e = await payload(admin, o.id), r = await docusign(e.environment, e.account_ref, f).read(o.external_id!); checked++;
      for (const p of [...(r.recipients?.signers ?? []), ...(r.recipients?.carbonCopies ?? [])]) {
        const email = (o.ds_recipients as { position: number; email: string }[]).find((x) => String(x.position) === p.recipientId)?.email, ev = p.status === "completed" ? "signed" : EVENTS[p.status];
        if (email && ev && ev !== "sent") await record(admin, o.external_id!, e.account_ref, e.environment, `check:${ev}:${p.recipientId}`, ev, p.signedDateTime ?? p.declinedDateTime ?? p.deliveredDateTime, email, p.declinedReason);
      }
      // An expired envelope is reported as voided with a standard reason.
      const ev = r.status === "voided" && /expired/i.test(r.voidedReason ?? "") ? "expired" : EVENTS[r.status];
      if (ev && ev !== "sent") await record(admin, o.external_id!, e.account_ref, e.environment, `check:${ev}`, ev, r.statusChangedDateTime, null, r.voidedReason);
    } catch (x) { errors.push(x instanceof Error ? x.message : "failed"); if (x instanceof DocusignError && x.status === 429) break; }
  }
  const { data: todo } = await admin.from("ds_envelopes").select("id, filing_tries").eq("status", "completed").in("filing", ["waiting", "failed"]).lt("filing_tries", 20).limit(10);
  for (const t of todo ?? []) if (await fileEnvelope(admin, t.id, f)) filed++; else errors.push("A signed agreement could not be filed.");
  if (errors.length) throw new Error(errors[0]);
  return { settled, checked, filed };
}
