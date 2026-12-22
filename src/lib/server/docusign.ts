import "server-only";
import { createHmac, createSign, timingSafeEqual } from "node:crypto";
import type { SupabaseClient } from "@supabase/supabase-js";
import { encryptBlob, sha256, sniff } from "./crypto";

/**
 * DocuSign eSignature for the company-owned account. Everything is optional: without these variables nothing is sent.
 * The person never holds a DocuSign token. The server signs in with the integration key (JWT) and checks the account on every call.
 * The database decides who may send what (ds_begin_send); this file only carries it out.
 *
 * A package is one or more envelopes (ds_parts), one for each group of documents that the same people may see. We do not use DocuSign's
 * own document visibility: it works only when the account has it switched on, and has limits with templates. Every id below is the id of one envelope,
 * unless it is named packageId.
 */
type Fetcher = typeof fetch;
export type DsPayload = {
  id: string; envelope_id: string; part: number; tries: number; sent_at: string | null; ref: string; title: string; message: string | null; expires_on: string; remind_days: number; environment: string; account_ref: string; external_id: string | null; status: string;
  link_kind: string; link_id: string; send_started_at: string | null; sent_by: string | null; private: boolean;
  documents: { position: number; title: string; external_id: string; prefill: Record<string, string>; fields: { key: string }[]; kind: string }[];
  recipients: { position: number; name: string; email: string; role: string; routing: number; status: string }[];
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
    async updatePerson(externalId: string, copy: boolean, person: { recipientId: string; name?: string; email?: string }) {
      const j = (await (await call(`/envelopes/${encodeURIComponent(externalId)}/recipients`, { method: "PUT", body: JSON.stringify({ [copy ? "carbonCopies" : "signers"]: [person] }) })).json()) as { recipientUpdateResults?: { errorDetails?: { errorCode?: string } }[] };
      // DocuSign answers 200 here even when it refuses the change.
      const code = j.recipientUpdateResults?.map((x) => x.errorDetails?.errorCode).find((c) => c && c !== "SUCCESS");
      if (code) throw new DocusignError(`DocuSign refused the correction, ${code}.`, true, 400);
    },
    async expiry(externalId: string) { return ((await (await call(`/envelopes/${encodeURIComponent(externalId)}/notification`)).json()) as { expirations?: { expireAfter?: string } }).expirations?.expireAfter ?? null; },
    async setExpiry(externalId: string, days: number, remind: number) { await call(`/envelopes/${encodeURIComponent(externalId)}/notification`, { method: "PUT", body: JSON.stringify(notification(days, remind)) }); },
    async void(externalId: string, reason: string) { await call(`/envelopes/${encodeURIComponent(externalId)}`, { method: "PUT", body: JSON.stringify({ status: "voided", voidedReason: reason.slice(0, 200) }) }); },
  };
}

/** Role names in the DocuSign templates: "Signer 1", "Signer 2", "Guarantor 1", "Company 1", "Copy 1", in the order of the package. */
const ROLE: Record<string, string> = { signer: "Signer", guarantor: "Guarantor", company_signer: "Company", copy: "Copy" };
const notification = (days: number, remind: number) => ({ useAccountDefaults: "false", reminders: { reminderEnabled: "true", reminderDelay: String(remind), reminderFrequency: String(remind) }, expirations: { expireEnabled: "true", expireAfter: String(days), expireWarn: String(Math.min(3, days - 1)) } });
/** DocuSign counts whole days from the moment of sending. */
const daysUntil = (date: string, from: number) => Math.max(1, Math.round((Date.parse(`${date}T00:00:00Z`) - from) / 86_400_000));
export function envelopeBody(e: DsPayload) {
  const count: Record<string, number> = {};
  const people = [...e.recipients].sort((a, b) => a.position - b.position).map((r) => { count[r.role] = (count[r.role] ?? 0) + 1; return { ...r, roleName: `${ROLE[r.role]} ${count[r.role]}` }; });
  const person = (r: (typeof people)[number]) => ({ recipientId: String(r.position), routingOrder: String(r.routing), name: r.name, email: r.email, roleName: r.roleName });
  // What we fill in belongs to the first signer; an envelope without one gives it to the first person who signs at all.
  const filler = (people.find((x) => x.role === "signer") ?? people.find((x) => x.role !== "copy"))?.position;
  return {
    transactionId: e.id, emailSubject: e.title.slice(0, 100), emailBlurb: e.message ?? "", status: "sent",
    customFields: { textCustomFields: [{ name: "crm_ref", value: e.ref, show: "false" }] },
    notification: notification(daysUntil(e.expires_on, Date.now()), e.remind_days),
    compositeTemplates: e.documents.map((d) => ({
      serverTemplates: [{ sequence: "1", templateId: d.external_id }],
      inlineTemplates: [{ sequence: "2", recipients: {
        signers: people.filter((r) => r.role !== "copy").map((r) => ({ ...person(r), ...(r.position === filler ? { tabs: { textTabs: d.fields.filter((f) => d.prefill[f.key]).map((f) => ({ tabLabel: f.key, value: d.prefill[f.key], locked: "true" })) } } : {}) })),
        carbonCopies: people.filter((r) => r.role === "copy").map(person) } }],
    })),
  };
}

type DsPerson = { recipientId: string; status: string; name?: string; email?: string; signedDateTime?: string; deliveredDateTime?: string; declinedDateTime?: string; declinedReason?: string };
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
  // The person is known by the number we gave them, which stays when an address is corrected. The database refuses a number outside the envelope.
  if (scope === "recipient" && !m.data.recipientId) return "unknown_recipient";
  const person = scope === "recipient" ? m.data.recipientId : null;
  return record(admin, m.data.envelopeId, m.data.accountId, s?.environment ?? "sandbox", `${m.event}:${m.data.recipientId ?? ""}:${m.generatedDateTime ?? ""}`, event, m.generatedDateTime, person, m.data.envelopeSummary?.voidedReason);
}
async function record(admin: SupabaseClient, external: string, account: string, environment: string, key: string, event: string, at?: string, person: string | null = null, detail: string | null = null) {
  const { data, error } = await admin.rpc("ds_event", { p_external: external, p_account: account, p_environment: environment, p_key: key.slice(0, 200), p_event: event, p_at: at && !Number.isNaN(Date.parse(at)) ? at : new Date().toISOString(), p_recipient: person, p_detail: detail ?? null });
  if (error) throw new Error(error.message);
  return data as string;
}

const payload = async (admin: SupabaseClient, id: string) => { const { data, error } = await admin.rpc("ds_payload", { p_id: id }); if (error || !data) throw new Error("Envelope not found."); return data as DsPayload; };
const settle = async (admin: SupabaseClient, id: string, external: string | null, error: string | null, certain: boolean) => { const r = await admin.rpc("ds_sent", { p_id: id, p_external: external, p_error: error, p_certain: certain }); if (r.error) throw new Error(r.error.message); };

type Result = { ok: boolean; message: string };
const OPEN = ["sent", "viewed", "partly_signed", "undelivered"];
const reason = (x: unknown) => (x instanceof Error ? x.message : "failed");

/** Sends one envelope that the database has reserved. */
async function sendPart(admin: SupabaseClient, id: string, f: Fetcher): Promise<Result> {
  const e = await payload(admin, id);
  if (e.status !== "sending" || e.external_id) return { ok: true, message: "Already sent." };
  try {
    if (!docusignReady()) throw new DocusignError("The DocuSign keys are missing on the server.", true);
    const ds = docusign(e.environment, e.account_ref, f);
    // A second try first asks whether the earlier one arrived after all.
    const earlier = e.tries > 1 ? await ds.find(e.id).catch(() => { throw new DocusignError("DocuSign could not be asked about the earlier try.", true); }) : null;
    await settle(admin, id, earlier ?? (await ds.create(e)), null, true);
    return { ok: true, message: "Sent for signature." };
  } catch (x) {
    const certain = x instanceof DocusignError && x.certain;
    await settle(admin, id, null, reason(x), certain);
    return { ok: false, message: certain ? `${reason(x)} Nothing was sent.` : `${reason(x)} We check whether it went out before anything is sent again.` };
  }
}
/** Runs after ds_begin_send. Stops at the first envelope that fails, so a fault in one does not leave more of them half done. */
export async function sendEnvelope(admin: SupabaseClient, packageId: string, f: Fetcher = fetch): Promise<Result> {
  const { data, error } = await admin.from("ds_parts").select("id, position, status").eq("envelope_id", packageId).order("position");
  if (error) throw new Error(error.message);
  const all = data ?? [], go = all.filter((p) => p.status === "sending");
  let sent = 0, failed: Result | null = null;
  for (const p of go) {
    if (failed) { await settle(admin, p.id, null, "Not tried, because an earlier envelope did not go out.", true); continue; }
    const r = await sendPart(admin, p.id, f);
    if (r.ok) sent++; else failed = all.length === 1 ? r : { ok: false, message: `${sent} of ${all.length} envelopes went out. Envelope ${p.position}: ${r.message}` };
  }
  const held = all.filter((p) => p.status === "waiting").length;
  return failed ?? { ok: true, message: !go.length ? "Already sent." : all.length === 1 ? "Sent for signature." : `${sent} envelope${sent === 1 ? "" : "s"} sent for signature.${held ? ` ${held} more follow${held === 1 ? "s" : ""} when the earlier signers are done.` : ""}` };
}

/** Reads one envelope and records what DocuSign says about it and its people. */
async function readPart(admin: SupabaseClient, ds: ReturnType<typeof docusign>, e: DsPayload): Promise<DsEnvelope> {
  const r = await ds.read(e.external_id!);
  for (const p of [...(r.recipients?.signers ?? []), ...(r.recipients?.carbonCopies ?? [])]) {
    const ev = p.status === "completed" ? "signed" : EVENTS[p.status];
    // A corrected address can fail again, so that one is counted for each address.
    if (ev && ev !== "sent") await record(admin, e.external_id!, e.account_ref, e.environment, `check:${ev}:${p.recipientId}${ev === "undelivered" ? `:${p.email ?? ""}` : ""}`, ev, p.signedDateTime ?? p.declinedDateTime ?? p.deliveredDateTime, p.recipientId, p.declinedReason);
  }
  // An expired envelope is reported as voided with a standard reason.
  const ev = r.status === "voided" && /expired/i.test(r.voidedReason ?? "") ? "expired" : EVENTS[r.status];
  if (ev && ev !== "sent") await record(admin, e.external_id!, e.account_ref, e.environment, `check:${ev}`, ev, r.statusChangedDateTime, null, r.voidedReason);
  return r;
}

/** Runs after ds_authorize, and again from the scheduled job until DocuSign confirms. Looks first: what was signed in the meantime stays signed. */
export async function voidPackage(admin: SupabaseClient, packageId: string, f: Fetcher = fetch): Promise<Result> {
  const { data, error } = await admin.from("ds_parts").select("id, position, status, void_reason").eq("envelope_id", packageId).order("position");
  if (error) throw new Error(error.message);
  const errors: string[] = [], later = (data ?? []).some((p) => p.status === "sending" && p.void_reason);
  for (const p of (data ?? []).filter((x) => x.void_reason && OPEN.includes(x.status))) try {
    const e = await payload(admin, p.id), ds = docusign(e.environment, e.account_ref, f), r = await readPart(admin, ds, e);
    if (["voided", "completed", "declined"].includes(r.status)) continue;
    await ds.void(e.external_id!, p.void_reason!);
    await record(admin, e.external_id!, e.account_ref, e.environment, "void", "voided", undefined, null, p.void_reason);
  } catch (x) { errors.push(reason(x)); }
  if (errors.length) return { ok: false, message: `${errors[0]} It is tried again every five minutes until DocuSign confirms.` };
  return { ok: true, message: later ? "Voided. One envelope was never confirmed; it is voided too if it turns out to have gone out." : "Voided. The signers are told why." };
}
export async function resendPackage(admin: SupabaseClient, packageId: string, note: string, f: Fetcher = fetch): Promise<Result> {
  const { data, error } = await admin.from("ds_parts").select("id, position").eq("envelope_id", packageId).in("status", OPEN).is("void_reason", null).order("position");
  if (error) throw new Error(error.message);
  const errors: string[] = [];
  for (const p of data ?? []) try {
    const e = await payload(admin, p.id);
    await docusign(e.environment, e.account_ref, f).resend(e.external_id!);
    await record(admin, e.external_id!, e.account_ref, e.environment, `resend:${new Date().toISOString()}`, "sent", undefined, null, note || null);
  } catch (x) { errors.push(`Envelope ${p.position}: ${reason(x)}`); }
  return errors.length ? { ok: false, message: `Not sent again. ${errors.join(" ")}` } : { ok: true, message: "Sent again to whoever has not signed." };
}

type Change = { id: number; envelope_id: string; kind: "person" | "expiry"; position: number | null; name: string | null; email: string | null; expires_on: string | null; status: string };
/**
 * Carries an approved correction to every envelope that is still open. It compares first and changes only what differs, because DocuSign sends a new
 * e-mail each time an address is given. So it can be repeated after an unclear answer. Envelopes that are not out yet take the new details when they go.
 */
export async function applyChange(admin: SupabaseClient, changeId: number, f: Fetcher = fetch): Promise<Result> {
  const { data: c, error } = await admin.from("ds_changes").select("*").eq("id", changeId).single<Change>();
  if (error || !c) throw new Error("Correction not found.");
  if (c.status !== "sending") return { ok: true, message: "This was already settled." };
  const { data: parts, error: bad } = await admin.from("ds_parts").select("id, position").eq("envelope_id", c.envelope_id).in("status", OPEN).order("position");
  if (bad) throw new Error(bad.message);
  const done: number[] = [];
  const finish = async (text: string | null, certain: boolean) => { const r = await admin.rpc("ds_change_done", { p_change: c.id, p_parts: done, p_error: text, p_certain: certain }); if (r.error) throw new Error(r.error.message); };
  try {
    if (!docusignReady()) throw new DocusignError("The DocuSign keys are missing on the server.", false);
    for (const p of parts ?? []) {
      const e = await payload(admin, p.id), who = e.recipients.find((r) => r.position === c.position);
      if (c.kind === "person" && (!who || who.status === "signed")) continue;
      const ds = docusign(e.environment, e.account_ref, f);
      if (c.kind === "expiry") {
        const days = daysUntil(c.expires_on!, Date.parse(e.sent_at!));
        if ((await ds.expiry(e.external_id!)) !== String(days)) await ds.setExpiry(e.external_id!, days, e.remind_days);
      } else {
        const copy = who!.role === "copy", r = await ds.read(e.external_id!), now = (copy ? r.recipients?.carbonCopies : r.recipients?.signers)?.find((x) => x.recipientId === String(c.position));
        if (!now) throw new DocusignError("DocuSign does not know this person.", true, 404);
        const name = now.name !== c.name, email = now.email?.toLowerCase() !== c.email;
        if (name || email) await ds.updatePerson(e.external_id!, copy, { recipientId: now.recipientId, ...(name ? { name: c.name! } : {}), ...(email ? { email: c.email! } : {}) });
      }
      done.push(p.position);
    }
    await finish(null, true);
    return { ok: true, message: "Corrected." };
  } catch (x) {
    // Only a refusal of this very change ends it. A sign-in fault or too many calls is tried again.
    const certain = x instanceof DocusignError && x.certain && [400, 404, 409, 422].includes(x.status);
    await finish(`${reason(x)}${certain && done.length ? ` Corrected before that: envelope ${done.join(", ")}.` : ""}`, certain);
    return { ok: false, message: certain ? `${reason(x)} ${done.length ? "Only a part was corrected." : "Nothing was changed."}` : `${reason(x)} The correction is checked again within five minutes.` };
  }
}

/** Fetches the signed documents of one envelope and its certificate, checks them, and stores them encrypted. Only then is the agreement filed. */
export async function fileEnvelope(admin: SupabaseClient, id: string, f: Fetcher = fetch) {
  const e = await payload(admin, id);
  try {
    const ds = docusign(e.environment, e.account_ref, f), list = await ds.documents(e.external_id!);
    const docs = list.filter((d) => d.type === "content").sort((a, b) => Number(a.order ?? a.documentId) - Number(b.order ?? b.documentId));
    if (docs.length !== e.documents.length) throw new Error(`Expected ${e.documents.length} signed document(s), DocuSign has ${docs.length}. Each template must hold exactly one document.`);
    const parts = [...docs.map((d, i) => ({ part: "document", position: e.documents[i].position, id: d.documentId })), { part: "certificate", position: 0, id: "certificate" }];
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

/** Every five minutes: settle what is unclear, send what has waited for its turn and file what is complete. Once an hour: ask DocuSign about anything still open, in case a message was lost. */
export async function syncDocusign(admin: SupabaseClient, f: Fetcher = fetch, now = new Date()) {
  if (!docusignReady()) return { skipped: "not configured" };
  let settled = 0, filed = 0, checked = 0, sent = 0; const errors: string[] = [], ago = (ms: number) => new Date(now.getTime() - ms).toISOString();
  const { data: unclear } = await admin.from("ds_parts").select("id, send_started_at").eq("status", "sending").lt("send_started_at", ago(120_000)).limit(20);
  for (const u of unclear ?? []) try {
    const e = await payload(admin, u.id), found = await docusign(e.environment, e.account_ref, f).find(e.id);
    // Still nothing after 15 minutes means it never arrived, so it may be sent again.
    if (found) { await settle(admin, u.id, found, null, true); settled++; } else if (now.getTime() - Date.parse(u.send_started_at) > 900_000) { await settle(admin, u.id, null, "DocuSign has no record of this send.", true); settled++; }
  } catch (x) { errors.push(reason(x)); }
  const { data: ending } = await admin.from("ds_parts").select("envelope_id").not("void_reason", "is", null).in("status", OPEN).lt("void_at", ago(120_000)).limit(20);
  for (const id of new Set((ending ?? []).map((x) => x.envelope_id as string))) { const r = await voidPackage(admin, id, f); if (!r.ok) errors.push(r.message); }
  const { data: changes } = await admin.from("ds_changes").select("id").eq("status", "sending").lt("started_at", ago(120_000)).limit(20);
  for (const c of changes ?? []) try { const r = await applyChange(admin, c.id, f); if (!r.ok) errors.push(r.message); } catch (x) { errors.push(reason(x)); }
  if (now.getUTCMinutes() < 5) {
    const { data: open } = await admin.from("ds_parts").select("id").in("status", OPEN).limit(100);
    for (const o of open ?? []) try { const e = await payload(admin, o.id); await readPart(admin, docusign(e.environment, e.account_ref, f), e); checked++; }
    catch (x) { errors.push(reason(x)); if (x instanceof DocusignError && x.status === 429) break; }
  }
  const { data: next, error: held } = await admin.rpc("ds_next");
  if (held) errors.push(held.message);
  for (const id of (next ?? []) as string[]) try { const r = await sendPart(admin, id, f); if (r.ok) sent++; else errors.push(r.message); } catch (x) { errors.push(reason(x)); }
  const { data: todo } = await admin.from("ds_parts").select("id, filing_tries").eq("status", "completed").in("filing", ["waiting", "failed"]).lt("filing_tries", 20).limit(10);
  for (const t of todo ?? []) if (await fileEnvelope(admin, t.id, f)) filed++; else errors.push("A signed agreement could not be filed.");
  if (errors.length) throw new Error(errors[0]);
  return { settled, checked, sent, filed };
}
