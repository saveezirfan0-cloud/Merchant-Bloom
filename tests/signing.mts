/**
 * Split DocuSign packages against a pretend DocuSign and a pretend database: no account, no network, synthetic names only.  npm run test:signing
 * What the database itself decides (the split, approval, counting, order) is tested in tests/db/99c_signing_views.sql.
 */
import { generateKeyPairSync } from "node:crypto";
import type { SupabaseClient } from "@supabase/supabase-js";
import { PDFDocument } from "pdf-lib";
import { applyChange, envelopeBody, receive, resendPackage, sendEnvelope, syncDocusign, voidPackage, type DsPayload } from "../src/lib/server/docusign";
import { orderNotes } from "../src/lib/signing";

let failures = 0;
const check = (ok: boolean, msg: string, seen?: unknown) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok ? "" : ` (${JSON.stringify(seen)})`}`); if (!ok) failures++; };
const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048, privateKeyEncoding: { type: "pkcs8", format: "pem" }, publicKeyEncoding: { type: "spki", format: "pem" } });
Object.assign(process.env, { DOCUSIGN_BASE_URL: "https://demo.docusign.net", DOCUSIGN_INTEGRATION_KEY: "k", DOCUSIGN_USER_ID: "u", DOCUSIGN_PRIVATE_KEY: privateKey, VAULT_ENCRYPTION_KEY: Buffer.alloc(32, 7).toString("base64") });

// ---- the pretend DocuSign
type Env = { id: string; tx: string; status: string; body: ReturnType<typeof envelopeBody>; people: Record<string, { name: string; email: string; status: string }>; expireAfter: string };
const pdf = await (async () => { const d = await PDFDocument.create(); d.addPage().drawText("Signed"); return Buffer.from(await d.save()); })();
const svc = { envs: [] as Env[], calls: [] as string[], fail: null as null | ((call: string) => "lost" | "lost-after" | "refuse" | "busy" | "signed" | undefined) };
const fake = (async (input: string | URL | Request, init?: RequestInit) => {
  const u = new URL(String(input)), json = (b: object, status = 200) => new Response(JSON.stringify(b), { status });
  if (u.pathname.endsWith("/token")) return json({ access_token: "t", expires_in: 3600 });
  const path = u.pathname.split("/envelopes")[1], e = svc.envs.find((x) => path.split("/")[1] === x.id), body = init?.body ? JSON.parse(String(init.body)) : {}, call = `${init?.method ?? "GET"} ${path}${u.search}`, how = svc.fail?.(call);
  svc.calls.push(call);
  if (how === "lost") throw new Error("socket closed");
  if (how === "busy") return json({ errorCode: "HOURLY_APIINVOCATION_LIMIT_EXCEEDED" }, 429);
  if (how === "refuse") return json({ errorCode: "INVALID_REQUEST_PARAMETER" }, 400);
  if (how === "signed") return json({ recipientUpdateResults: [{ recipientId: "1", errorDetails: { errorCode: "RECIPIENT_UPDATE_FAILED" } }] });
  const answer = (() => {
    if (!path && init?.method === "POST") {
      const r = body.compositeTemplates[0].inlineTemplates[0].recipients, id = `env-${svc.envs.length + 1}`;
      svc.envs.push({ id, tx: body.transactionId, status: "sent", body, expireAfter: body.notification.expirations.expireAfter, people: Object.fromEntries([...r.signers, ...r.carbonCopies].map((p: { recipientId: string; name: string; email: string }) => [p.recipientId, { name: p.name, email: p.email, status: "sent" }])) });
      return json({ envelopeId: id }, 201);
    }
    if (!path) return json({ envelopes: svc.envs.filter((x) => x.tx === u.searchParams.get("transaction_ids")).map((x) => ({ envelopeId: x.id })) });
    if (!e) return json({ errorCode: "ENVELOPE_DOES_NOT_EXIST" }, 404);
    if (path.endsWith("/documents")) return json({ envelopeDocuments: [...e.body.compositeTemplates.map((_: unknown, i: number) => ({ documentId: String(i + 1), type: "content", order: String(i + 1) })), { documentId: "certificate", type: "summary" }] });
    if (path.includes("/documents/")) return new Response(new Uint8Array(pdf));
    if (path.endsWith("/recipients")) { for (const p of [...(body.signers ?? []), ...(body.carbonCopies ?? [])]) Object.assign(e.people[p.recipientId], p); return json({ recipientUpdateResults: [{ recipientId: "1", errorDetails: { errorCode: "SUCCESS" } }] }); }
    if (path.endsWith("/notification")) { if (init?.method === "PUT") e.expireAfter = body.expirations.expireAfter; return json({ expirations: { expireAfter: e.expireAfter } }); }
    if (init?.method === "PUT") { if (body.status) { if (e.status === "completed") return json({ errorCode: "ENVELOPE_CANNOT_VOID" }, 400); e.status = body.status; } return json({}); }
    return json({ status: e.status, recipients: { signers: Object.entries(e.people).map(([recipientId, p]) => ({ recipientId, ...p })) } });
  })();
  if (how === "lost-after") throw new Error("socket closed");
  return answer;
}) as typeof fetch;

// ---- the pretend database: the tables as plain rows, and the few functions the server calls
type Row = Record<string, unknown>;
const db: Record<string, Row[]> = { ds_settings: [{ environment: "sandbox" }], ds_parts: [], ds_changes: [], vault_documents: [] };
const packs: Record<string, DsPayload> = {}, rpcs: { name: string; a: Row }[] = [];
const part = (id: string) => db.ds_parts.find((p) => p.id === id)!;
const run: Record<string, (a: Row) => unknown> = {
  ds_payload: (a) => { const p = part(a.p_id as string), change = packs[p.envelope_id as string], see = (n: number) => (p.documents as number[]).includes(n);
    return { ...change, id: p.id, part: p.position, status: p.status, external_id: p.external_id ?? null, tries: p.tries ?? 1, sent_at: p.sent_at, documents: change.documents.filter((d) => see(d.position)), recipients: change.recipients.filter((r) => (p.people as number[]).includes(r.position)) }; },
  ds_sent: (a) => { const p = part(a.p_id as string); if (a.p_external) Object.assign(p, { status: "sent", external_id: a.p_external, sent_at: new Date().toISOString() }); else if (a.p_certain) p.status = p.void_reason ? "voided" : "planned"; },
  ds_event: (a) => { const p = db.ds_parts.find((x) => x.external_id === a.p_external); if (!p) return "unknown_envelope"; if (!a.p_recipient && ["voided", "completed"].includes(a.p_event as string) && p.status !== "completed") p.status = a.p_event; return "applied"; },
  ds_change_done: (a) => { const c = db.ds_changes.find((x) => x.id === a.p_change)!; if (!a.p_error) c.status = "done"; else if (a.p_certain) c.status = "refused"; c.done = a.p_parts; },
  ds_next: () => { const go = db.ds_parts.filter((p) => p.status === "waiting" && p.turn); go.forEach((p) => (p.status = "sending")); return go.map((p) => p.id); },
  ds_filed: (a) => { const p = part(a.p_id as string); p.filing = a.p_error ? "failed" : "filed"; p.filed = a.p_documents; },
  store_vault_document: (a) => { const id = `doc-${db.vault_documents.length + 1}`; db.vault_documents.push({ id, purged_at: null, ...(a.p_doc as Row) }); return id; },
};
const admin = {
  rpc: async (name: string, a: Row = {}) => { rpcs.push({ name, a }); return { data: run[name](a) ?? null, error: null }; },
  from: (table: string) => {
    let rows = db[table]; const keep = (f: (r: Row) => boolean) => { rows = rows.filter(f); return q; };
    const q = { select: () => q, limit: () => q, order: (k: string) => { rows = [...rows].sort((a, b) => Number(a[k]) - Number(b[k])); return q; }, eq: (k: string, v: unknown) => keep((r) => r[k] === v), in: (k: string, v: unknown[]) => keep((r) => v.includes(r[k])), is: (k: string, v: unknown) => keep((r) => (r[k] ?? null) === v),
      not: (k: string, _is: string, v: unknown) => keep((r) => (r[k] ?? null) !== v), lt: (k: string, v: string | number) => keep((r) => r[k] !== undefined && (r[k] as string) < v), single: async () => ({ data: rows[0] ?? null, error: null }), then: (ok: (x: object) => unknown) => ok({ data: rows, error: null }) };
    return q;
  },
} as unknown as SupabaseClient;

const person = (position: number, name: string, role: string, routing: number) => ({ position, name, email: `${name.split(" ")[0].toLowerCase()}@example.com`, role, routing, status: "sent" });
let n = 0;
/** Documents 1 and 3 for Olga, 2 for Pat, all for Vera who signs last. */
function pack(states = ["sending", "sending"], more: Row[] = [{}, {}]) {
  const id = `p${++n}`;
  packs[id] = { envelope_id: id, ref: `DS-${n}`, title: "T", message: null, expires_on: new Date(Date.now() + 20 * 86_400_000).toISOString().slice(0, 10), remind_days: 3, environment: "sandbox", account_ref: "acct", link_kind: "merchant", link_id: "m", sent_by: "s", private: false,
    documents: [1, 2, 3].map((p) => ({ position: p, title: `Doc ${p}`, external_id: `tpl-${p}`, prefill: { limit: `value-${p}` }, fields: [{ key: "limit" }], kind: "custom" })), recipients: [person(1, "Olga Owner", "signer", 1), person(2, "Pat Partner", "guarantor", 1), person(3, "Vera Company", "company_signer", 2)] } as unknown as DsPayload;
  [[1, 3], [2]].forEach((documents, i) => db.ds_parts.push({ id: `${id}-${i + 1}`, envelope_id: id, position: i + 1, documents, people: [i + 1, 3], status: states[i], filing: "none", filing_tries: 0, send_started_at: new Date().toISOString(), ...more[i] }));
  return id;
}
const states = (id: string) => db.ds_parts.filter((p) => p.envelope_id === id).map((p) => p.status).join();
const quiet = new Date(); if (quiet.getUTCMinutes() < 5) quiet.setUTCMinutes(5);
const old = () => new Date(quiet.getTime() - 300_000).toISOString();
const posts = () => svc.calls.filter((c) => c === "POST ").length;

// ---- sending [DS03]
let id = pack(); let r = await sendEnvelope(admin, id, fake);
check(r.ok && /^2 envelopes/.test(r.message) && states(id) === "sent,sent" && svc.envs.length === 2 && svc.envs[0].tx !== svc.envs[1].tx, "[DS03] A package for two groups goes out as two envelopes, each with its own id", r);
const [one, two] = svc.envs.map((e) => JSON.stringify(e.body));
check(one.includes("tpl-1") && one.includes("tpl-3") && !/tpl-2|value-2|pat@|Pat/.test(one) && two.includes("tpl-2") && !/tpl-1|tpl-3|value-1|value-3|olga@|Olga/.test(two), "[DS03] Neither envelope holds a document, a filled field or a person of the other", { one, two });
const roles = svc.envs[1].body.compositeTemplates[0].inlineTemplates[0].recipients.signers;
check(roles[0].roleName === "Guarantor 1" && roles[1].roleName === "Company 1" && roles[1].routingOrder === "2" && JSON.stringify(roles[0]).includes("value-2") && !JSON.stringify(roles[1]).includes("value-2"), "[DS03] In an envelope without a \"signer\" the first person who signs gets the filled fields, and the order stays", roles);
let was = posts(); r = await sendEnvelope(admin, id, fake);
check(posts() === was && r.message === "Already sent.", "[DS03] Doing it again sends nothing", r);

// ---- a half-sent package [DS03]
id = pack(); svc.fail = (c) => (c === "POST " ? "refuse" : undefined); was = posts(); r = await sendEnvelope(admin, id, fake); svc.fail = null;
check(!r.ok && states(id) === "planned,planned" && posts() === was + 1, "[DS03] When the first is refused the second is not even tried", r);
id = pack(); let k = 0; svc.fail = (c) => (c === "POST " && ++k === 2 ? "lost-after" : undefined); r = await sendEnvelope(admin, id, fake); svc.fail = null;
check(!r.ok && states(id) === "sent,sending" && /1 of 2 envelopes went out\. Envelope 2/.test(r.message), "[DS03] A lost answer for the second leaves it open and says which one", r);
Object.assign(part(`${id}-2`), { send_started_at: old() }); was = posts(); await syncDocusign(admin, fake, quiet);
check(states(id) === "sent,sent" && posts() === was, "[DS03] The check finds it by its own id; nothing is sent twice", states(id));
id = pack(["sent", "sending"], [{ external_id: "x" }, { tries: 2 }]); svc.envs.push({ ...svc.envs[0], id: "late", tx: `${id}-2` }); was = posts(); await sendEnvelope(admin, id, fake);
check(part(`${id}-2`).external_id === "late" && posts() === was, "[DS03] A second try first asks whether the earlier one arrived");
id = pack(["completed", "waiting"], [{ filing: "filed" }, {}]); was = posts(); await syncDocusign(admin, fake, quiet);
check(states(id) === "completed,waiting" && posts() === was, "[DS03] An envelope that waits for its turn stays");
part(`${id}-2`).turn = true; await syncDocusign(admin, fake, quiet);
check(states(id) === "completed,sent" && posts() === was + 1, "[DS03] and goes out by itself when its turn comes", states(id));

// ---- filing [DS03, DS10]
id = pack(); await sendEnvelope(admin, id, fake); part(`${id}-1`).status = "completed"; part(`${id}-1`).filing = "waiting"; await syncDocusign(admin, fake, quiet);
check(JSON.stringify((part(`${id}-1`).filed as Row[]).map((f) => [f.part, f.position])) === '[["document",1],["document",3],["certificate",0]]' && part(`${id}-2`).filing === "none", "[DS03] A complete envelope is filed under the numbers of its own documents, with its certificate, while the other is still open", part(`${id}-1`));

// ---- messages from DocuSign
await receive(admin, { event: "recipient-completed", generatedDateTime: new Date().toISOString(), data: { accountId: "acct", envelopeId: "env-1", recipientId: "3" } });
check(rpcs.at(-1)!.name === "ds_event" && rpcs.at(-1)!.a.p_recipient === "3", "[DS08] A message is tied to the person's number, not to an address that may be corrected", rpcs.at(-1));

// ---- void [DS08]
const sent = async () => { const p = pack(); await sendEnvelope(admin, p, fake); return { p, a: svc.envs.at(-2)!, b: svc.envs.at(-1)! }; };
let x = await sent(); x.a.status = "completed"; for (const y of [1, 2]) part(`${x.p}-${y}`).void_reason = "Wrong terms";
r = await voidPackage(admin, x.p, fake);
check(r.ok && states(x.p) === "completed,voided" && x.b.status === "voided" && !svc.calls.includes(`PUT /${x.a.id}`), "[DS08] Voiding looks first: an envelope signed in the meantime stays signed, the other is voided", { r, s: states(x.p) });
x = await sent(); for (const y of [1, 2]) Object.assign(part(`${x.p}-${y}`), { void_reason: "Wrong terms", void_at: old() });
svc.fail = (c) => (c === `PUT /${x.b.id}` ? "lost" : undefined); r = await voidPackage(admin, x.p, fake); svc.fail = null;
check(!r.ok && states(x.p) === "voided,sent" && /tried again/.test(r.message), "[DS08] An unclear void stays open for that envelope only", r);
await syncDocusign(admin, fake, quiet);
check(states(x.p) === "voided,voided" && x.b.status === "voided", "[DS08] and the scheduled job finishes it", states(x.p));
x = await sent(); Object.assign(part(`${x.p}-1`), { status: "completed" }); r = await resendPackage(admin, x.p, "", fake);
check(r.ok && svc.calls.filter((c) => c.includes("resend_envelope")).join() === `PUT /${x.b.id}?resend_envelope=true`, "[DS08] A reminder goes only to envelopes that are still open");

// ---- correct [DS08]
const change = (p: string, c: Row) => { db.ds_changes.push({ id: db.ds_changes.length + 1, envelope_id: p, status: "sending", started_at: old(), ...c }); return db.ds_changes.length; };
const puts = (e: Env) => svc.calls.filter((c) => c.startsWith(`PUT /${e.id}`)).length;
x = await sent(); let c = change(x.p, { kind: "person", position: 3, name: "Vera Company", email: "vera.new@example.com" });
k = 0; svc.fail = (s) => (/^PUT .*recipients/.test(s) && ++k === 2 ? "lost-after" : undefined); r = await applyChange(admin, c, fake); svc.fail = null;
check(!r.ok && db.ds_changes[c - 1].status === "sending" && x.a.people["3"].email === "vera.new@example.com", "[DS08] A correction with an unclear answer stays open", r);
await syncDocusign(admin, fake, quiet);
check(db.ds_changes[c - 1].status === "done" && String(db.ds_changes[c - 1].done) === "1,2" && puts(x.a) === 1 && puts(x.b) === 1, "[DS08] The next check sees it arrived in both envelopes and sends no second e-mail", { c: db.ds_changes[c - 1], a: puts(x.a), b: puts(x.b) });
x = await sent(); c = change(x.p, { kind: "person", position: 1, name: "Olga Owens", email: "olga@example.com" }); svc.calls.length = 0; r = await applyChange(admin, c, fake);
check(r.ok && x.a.people["1"].name === "Olga Owens" && puts(x.b) === 0 && !svc.calls.some((s) => s.includes(x.b.id)), "[DS08] Only the envelopes of that person are touched", svc.calls);
x = await sent(); c = change(x.p, { kind: "person", position: 1, name: "Olga Owner", email: "o@example.com" }); svc.fail = (s) => (/^PUT .*recipients/.test(s) ? "signed" : undefined); r = await applyChange(admin, c, fake); svc.fail = null;
check(!r.ok && db.ds_changes[c - 1].status === "refused" && /RECIPIENT_UPDATE_FAILED/.test(r.message), "[DS08] A refusal inside a friendly answer is seen as a refusal", r);
x = await sent(); c = change(x.p, { kind: "expiry", expires_on: new Date(Date.now() + 45 * 86_400_000).toISOString().slice(0, 10) }); svc.fail = () => "busy"; r = await applyChange(admin, c, fake); svc.fail = null;
check(!r.ok && db.ds_changes[c - 1].status === "sending", "[DS08] Too many calls does not end the correction", r);
r = await applyChange(admin, c, fake);
check(r.ok && ["44", "45"].includes(x.a.expireAfter) && x.a.expireAfter === x.b.expireAfter && db.ds_changes[c - 1].status === "done", "[DS08] The new expiry date reaches every open envelope", x.a.expireAfter);

// ---- the order in plain words [DS03]
const three = [person(1, "Olga", "signer", 1), person(2, "Pat", "signer", 1), person(3, "Vera", "company_signer", 2)];
const said = orderNotes([{ position: 1, waits_for: [], people: [1, 3] }, { position: 2, waits_for: [], people: [2, 3] }], three);
check(said.length === 2 && said[0] === "Vera can open envelope 1 before Pat signed, because that person is not part of it.", "[DS03] What the order cannot promise across envelopes is said", said);
check(orderNotes([{ position: 1, waits_for: [], people: [1] }, { position: 2, waits_for: [1], people: [3] }], [three[0], three[2]]).length === 0, "[DS03] and nothing is said when an envelope waits");

console.log(failures ? `\n${failures} FAILED` : "\nSIGNING TESTS PASSED"); process.exit(failures ? 1 : 0);
