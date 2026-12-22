/**
 * DocuSign and Google Sheets against a pretend service: no account, no network, synthetic names only.
 * Needs a freshly seeded local stack (NEXT_PUBLIC_SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, VAULT_ENCRYPTION_KEY).
 *   npm run test:connectors
 */
import { createHmac, generateKeyPairSync } from "node:crypto";
import { createClient } from "@supabase/supabase-js";
import { PDFDocument } from "pdf-lib";
import { docusign, envelopeBody, forgetToken, receive, sendEnvelope, syncDocusign, validSignature, type DsPayload } from "../src/lib/server/docusign";
import { refreshSheet } from "../src/lib/server/drive";
import { decryptBlob } from "../src/lib/server/crypto";

const url = process.env.NEXT_PUBLIC_SUPABASE_URL ?? "";
if (!/^http:\/\/(127\.0\.0\.1|localhost)/.test(url)) throw new Error("This test writes records. It runs only against a local stack.");
const admin = createClient(url, process.env.SUPABASE_SERVICE_ROLE_KEY!, { auth: { persistSession: false } });
let failures = 0;
const check = (ok: boolean, msg: string, seen?: unknown) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok ? "" : ` (${JSON.stringify(seen)})`}`); if (!ok) failures++; };
const must = async <T>(p: PromiseLike<{ data: T; error: { message: string } | null }>) => { const { data, error } = await p; if (error) throw new Error(error.message); return data as NonNullable<T>; };

const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048, privateKeyEncoding: { type: "pkcs8", format: "pem" }, publicKeyEncoding: { type: "spki", format: "pem" } });
Object.assign(process.env, { DOCUSIGN_BASE_URL: "https://demo.docusign.net", DOCUSIGN_INTEGRATION_KEY: "test-key", DOCUSIGN_USER_ID: "test-user", DOCUSIGN_PRIVATE_KEY: privateKey, DOCUSIGN_CONNECT_KEYS: "old-connect-key-0000,new-connect-key-1111", GOOGLE_SHEETS_KEY: JSON.stringify({ client_email: "crm@example.iam", private_key: privateKey }) });

// ---- the pretend services
const pdf = async (t: string) => { const d = await PDFDocument.create(); d.addPage().drawText(t); return Buffer.from(await d.save()); };
const files: Record<string, Buffer> = { "1": await pdf("Signed agreement"), certificate: await pdf("Certificate of completion") };
const tag = Date.now().toString(36);
const svc = { mode: "ok" as "ok" | "timeout" | "refuse" | "broken-pdf", created: [] as { id: string; tx: string; body: ReturnType<typeof envelopeBody> }[], hosts: new Set<string>(), sheet: [] as string[][], sheetStatus: 200, read: {} as object };
const fake = (async (input: string | URL | Request, init?: RequestInit) => {
  const u = new URL(String(input)); svc.hosts.add(u.hostname);
  const json = (b: object, status = 200) => new Response(JSON.stringify(b), { status });
  if (u.pathname.endsWith("/token")) return json({ access_token: "t", expires_in: 3600 });
  if (u.hostname === "sheets.googleapis.com") return json({ values: svc.sheet }, svc.sheetStatus);
  if (u.pathname.endsWith("/envelopes") && init?.method === "POST") {
    if (svc.mode === "refuse") return json({ errorCode: "INVALID_REQUEST_PARAMETER" }, 400);
    const body = JSON.parse(String(init.body)), id = `env-${tag}-${svc.created.length + 1}`; svc.created.push({ id, tx: body.transactionId, body });
    if (svc.mode === "timeout") throw new Error("socket closed");
    return json({ envelopeId: id }, 201);
  }
  if (u.pathname.endsWith("/envelopes")) return json({ envelopes: svc.created.filter((c) => c.tx === u.searchParams.get("transaction_ids")).map((c) => ({ envelopeId: c.id })) });
  if (u.pathname.endsWith("/documents")) return json({ envelopeDocuments: [{ documentId: "1", type: "content", order: "1" }, { documentId: "certificate", type: "summary" }] });
  const doc = u.pathname.match(/\/documents\/(\w+)$/); if (doc) return new Response(new Uint8Array(svc.mode === "broken-pdf" ? Buffer.from("<html>busy</html>") : files[doc[1]]));
  return json(svc.read);
}) as typeof fetch;

// ---- one prepared package
const merchant = (await must(admin.from("merchants").select("id, mid").limit(1)))[0], account = `acct-${tag}`;
await must(admin.from("ds_settings").update({ enabled: true, account_ref: account, environment: "sandbox", allowance: 100, used: 0 }).eq("id", true).select());
const template = (await must(admin.from("ds_templates").insert({ name: `Agreement ${tag}`, kind: "custom", external_id: "tpl-1", sensitive: false, fields: [{ key: "legal_name", label: "Legal name" }] }).select("id")))[0];
async function pack(status = "sending") {
  const e = (await must(admin.from("ds_envelopes").insert({ environment: "sandbox", title: "Test agreement", link_kind: "merchant", link_id: merchant.id, expires_on: new Date(Date.now() + 20 * 86_400_000).toISOString().slice(0, 10), status, send_started_at: new Date().toISOString() }).select("id")))[0];
  await must(admin.from("ds_documents").insert({ envelope_id: e.id, position: 1, template_id: template.id, title: "Agreement", prefill: { legal_name: "Bloom Test LLC" } }).select());
  await must(admin.from("ds_recipients").insert([{ envelope_id: e.id, position: 1, name: "Olga Owner", email: "olga@example.com", role: "signer", routing: 1 }, { envelope_id: e.id, position: 2, name: "Vera Company", email: "vera@example.com", role: "company_signer", routing: 2 }]).select());
  // The one envelope of the package, with the id of the package, as ds_split makes it.
  await must(admin.from("ds_parts").insert({ id: e.id, envelope_id: e.id, position: 1, documents: [1], status, tries: 1, send_started_at: new Date().toISOString() }).select());
  await must(admin.from("ds_part_people").insert([1, 2].map((position) => ({ part_id: e.id, envelope_id: e.id, position }))).select());
  return e.id as string;
}
const state = async (id: string) => (await must(admin.from("ds_envelopes").select("status, filing, external_id, status_note, filing_tries").eq("id", id)))[0];
// Never earlier than the real time, or a send made "five minutes ago" lies in the future.
const quiet = new Date(); if (quiet.getUTCMinutes() < 5) quiet.setUTCMinutes(5); const hourly = new Date(); hourly.setUTCMinutes(1);

const a = await pack();
const r = await sendEnvelope(admin, a, fake);
check(r.ok && (await state(a)).status === "sent" && svc.created.length === 1, "[DS07] A package goes out once and its envelope ID is kept", r);
await sendEnvelope(admin, a, fake);
check(svc.created.length === 1, "[DS07] Repeating the call sends nothing");
const body = svc.created[0].body, inline = body.compositeTemplates[0].inlineTemplates[0].recipients;
check(inline.signers[0].roleName === "Signer 1" && inline.signers[1].roleName === "Company 1" && inline.signers[1].routingOrder === "2" && JSON.stringify(inline.signers[0]).includes("Bloom Test LLC") && !JSON.stringify(inline.signers[1]).includes("Bloom Test LLC"), "[DS02] Roles, order and prefilled fields reach the right signer", inline);
check([...svc.hosts].every((h) => ["demo.docusign.net", "account-d.docusign.com"].includes(h)), "[U61-06] Only the test hosts are contacted", [...svc.hosts]);
let wrong = ""; try { docusign("production", account, fake); } catch (x) { wrong = (x as Error).message; }
check(/does not match/.test(wrong), "[U61-06] The test address is refused for the live account", wrong);

svc.mode = "refuse"; forgetToken(); const b = await pack(); await sendEnvelope(admin, b, fake);
check((await state(b)).status === "ready", "[DS07] A refusal puts the package back, unsent", await state(b));
svc.mode = "timeout"; const c = await pack(); const before = svc.created.length; const rc = await sendEnvelope(admin, c, fake);
check(!rc.ok && (await state(c)).status === "sending", "[DS07] A lost answer stays open and is not sent again", await state(c));
svc.mode = "ok"; await must(admin.from("ds_parts").update({ send_started_at: new Date(Date.now() - 300_000).toISOString() }).eq("id", c).select());
await syncDocusign(admin, fake, quiet);
check((await state(c)).status === "sent" && svc.created.length === before + 1, "[DS07] The check finds it by our own ID: one envelope, not two", await state(c));

const ext = (await state(a)).external_id as string;
const msg = (event: string, recipientId?: string, at = new Date().toISOString(), acct = account) => ({ event, generatedDateTime: at, data: { accountId: acct, envelopeId: ext, recipientId } });
const raw = JSON.stringify(msg("envelope-completed")), sig = (k: string) => createHmac("sha256", k).update(raw).digest("base64");
check(validSignature(raw, [sig("new-connect-key-1111")]) && validSignature(raw, [null, sig("old-connect-key-0000")]) && !validSignature(raw, [sig("someone-elses-key-22")]) && !validSignature(`${raw} `, [sig("new-connect-key-1111")]) && !validSignature(raw, [null, ""]), "[DS07] Only messages signed with our keys count, also while keys change");
check(await receive(admin, msg("envelope-completed", undefined, undefined, "other")) === "wrong_account", "[DS07] Another account's message changes nothing");
const at = new Date().toISOString();
await receive(admin, msg("recipient-completed", "1", at));
check(await receive(admin, msg("recipient-completed", "1", at)) === "duplicate" && (await state(a)).status === "partly_signed", "[DS07] A repeated message counts once", await state(a));
check(await receive(admin, msg("envelope-completed")) === "recorded" && (await state(a)).status === "partly_signed", "[DS07] A message that arrives too early is kept but not believed");
svc.read = { status: "completed", recipients: { signers: [{ recipientId: "1", status: "completed" }, { recipientId: "2", status: "completed" }] } };
svc.mode = "broken-pdf"; await syncDocusign(admin, fake, hourly).catch(() => {});
check((await state(a)).status === "completed" && (await state(a)).filing === "failed", "[DS07, DS10] The hourly check recovers the lost message; a damaged file is not filed", await state(a));
svc.mode = "ok"; await syncDocusign(admin, fake, quiet); await syncDocusign(admin, fake, quiet);
const docs = await must(admin.from("vault_documents").select("id, sha256, file_name, private").like("file_name", `${(await must(admin.from("ds_envelopes").select("ref").eq("id", a)))[0].ref}%`));
check((await state(a)).filing === "filed" && docs.length === 2, "[DS10] Agreement and certificate are in the vault, once", docs);
const blob = (await must(admin.from("vault_blobs").select("*").eq("document_id", docs.find((d) => d.file_name.endsWith("-1.pdf"))!.id)))[0];
check(decryptBlob(blob).equals(files["1"]) && !Buffer.from(blob.ciphertext, "base64").includes("%PDF"), "[DS10] Stored encrypted, and it opens to the same file");
check(envelopeBody({ ...(await must(admin.rpc("ds_payload", { p_id: a })) as DsPayload) }).status === "sent", "The payload can be rebuilt for the record");

// ---- workbook
const src = (await must(admin.from("sheet_sources").insert({ name: `Book ${tag}`, file_ref: "file-1", tab: "Accounts", key_column: "MID", columns: ["Name", "Status"] }).select("*")))[0];
svc.sheet = [["MID", "Name", "Private notes", "Status"], ["T-1", "One", "secret", "Open"], ["T-2", "Two", "secret", "Open"]];
await refreshSheet(admin, src, fake);
const rows = await must(admin.from("sheet_rows").select("row_key, incoming").eq("source_id", src.id));
check(rows.length === 2 && !JSON.stringify(rows).includes("secret"), "[U60-23] Only approved columns are read", rows);
svc.sheet = [["MID", "Name"], ["T-1", "One"]]; const gone = await refreshSheet(admin, src, fake);
check(/Missing column: Status/.test(gone.problem ?? "") && (await must(admin.from("sheet_rows").select("id").eq("source_id", src.id))).length === 2, "[U60-23] A renamed column stops the refresh and keeps the last good rows", gone);
svc.sheetStatus = 403; const shut = await refreshSheet(admin, src, fake);
check(/not shared/.test(shut.problem ?? "") && (await must(admin.from("alerts").select("id").eq("dedupe_key", `sheet:${src.id}`).is("resolved_at", null))).length === 1, "[U61-01] Lost access raises one warning", shut);

await must(admin.from("ds_settings").update({ enabled: false, account_ref: null, allowance: null, used: 0 }).eq("id", true).select());
console.log(failures ? `\n${failures} FAILED` : "\nCONNECTOR TESTS PASSED"); process.exit(failures ? 1 : 0);
