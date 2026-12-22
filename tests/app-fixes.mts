/**
 * Security and form fixes in the app's own code. No network, no database: the services are pretended.
 *   npm run test:app
 */
import { readdirSync, readFileSync } from "node:fs";
import { deflateSync, inflateSync } from "node:zlib";
import type { SupabaseClient } from "@supabase/supabase-js";
import { NextRequest } from "next/server";
import { middleware } from "../src/middleware";
import { badNumber, num } from "../src/lib/form";
import { plainError } from "../src/lib/plain-error";
import { safeNextPath } from "../src/lib/safe-redirect";
import { toCsv } from "../src/lib/csv";
import { redact } from "../src/lib/redact";
import { logFailedSignIn } from "../src/lib/audit";
import { address, pollMailboxes, stripHtml, type Mail } from "../src/lib/server/mailbox";
import { drawnOk } from "../src/lib/server/signature";
import { buildSealedPdf } from "../src/lib/server/sealed-pdf";
import { sealPending } from "../src/lib/server/seal";
import { clientIp } from "../src/lib/server/site";
import { runSteps } from "../src/lib/server/steps";

let failures = 0;
const check = (ok: boolean, msg: string, seen?: unknown) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok ? "" : ` (${JSON.stringify(seen)})`}`); if (!ok) failures++; };

// ---- after signing in
const bad = ["/.//evil.example", "/x/..//evil.example/login", "/%2e//evil.example", "//evil.example", "/\\evil.example", "https://evil.example"].map((n) => safeNextPath(n));
check(bad.every((x) => x === "/dashboard"), "Sign-in never sends anyone to another site", bad);
check(safeNextPath("/merchants?q=a//b#x") === "/merchants?q=a//b#x", "A normal page still opens after signing in");

// ---- forms
const typed = new FormData(); for (const [k, v] of Object.entries({ costs: "5000 USD", fees: "$1,250.50", empty: "", pct: "5 pct", comma: "12,50", euro: "1.234,56", plain: "1250.5", less: "-.5" })) typed.append(k, v);
check(badNumber(typed, "fees", "empty", "absent") === null && !!badNumber(typed, "fees", "costs")?.startsWith('"5000 USD" is not a number') && !!badNumber(typed, "pct")?.startsWith('"5 pct"'), "A mistyped number is named, not saved as nothing", badNumber(typed, "costs"));
check(badNumber(typed, "comma") !== null && badNumber(typed, "euro") !== null && badNumber(typed, "plain", "less") === null && num(typed, "fees") === 1250.5 && num(typed, "less") === -0.5, "A decimal comma is refused, not read as thousands", [num(typed, "comma"), num(typed, "euro"), num(typed, "fees")]);
check(!/policy|merchants/.test(plainError('new row violates row-level security policy "merchants_module_insert" for table "merchants"')!) && plainError("Only the owner approves payouts.") === "Only the owner approves payouts.", "A database refusal reads as plain words");

// ---- the session ended
Object.assign(process.env, { NEXT_PUBLIC_SUPABASE_URL: "http://127.0.0.1:1", NEXT_PUBLIC_SUPABASE_ANON_KEY: "x" });
const to = async (path: string, init?: { method: string; headers?: Record<string, string> }) => (await middleware(new NextRequest(`http://app.example${path}`, init))).headers.get("location");
const send = { method: "POST", headers: { "next-action": "abc" } };
check((await to("/tasks", send)) === null, "A form sent after the session ended reaches the action, which answers itself");
check([await to("/tasks"), await to("/tasks", { method: "GET", headers: send.headers }), await to("/tasks", { method: "POST" }), await to("/api/export/merchants", send)].every((x) => x?.includes("/login")), "Everything else still goes to sign-in");
// The middleware lets those through, so no action may forget its own check. Sign-in, signing links and invitations have no account yet.
const files = (readdirSync("src/app", { recursive: true }) as string[]).filter((f) => /actions\.ts$/.test(f) && !/^(login|sign|welcome)\//.test(f));
const open = files.flatMap((f) => readFileSync(`src/app/${f}`, "utf8").split(/^export async function /m).slice(1).filter((b) => !/await (requireRole|requirePrivateOwner|getSession|loadSession)\(/.test(b)).map((b) => `${f} ${b.split("(")[0]}`));
check(files.length > 40 && !open.length, "Every action checks who is asking", open);

// ---- text that leaves
check(toCsv(["a", "b"], [["Shop\r=1+1", 2]]) === 'a,b\n"Shop\r=1+1",2\n', "A line break inside a name cannot start a new row", toCsv(["a", "b"], [["Shop\r=1+1", 2]]));
check(!/\d{3}/.test(redact("my social is 123456789, or 123.45.6789")) && redact("volume 12345678, phone 5550100200") === "volume 12345678, phone 5550100200", "A tax number is removed without a label", redact("my social is 123456789, or 123.45.6789"));

// ---- who sent it
const evil = "attacker@evil.example", victim = "victim@merchant.example";
check(address(`"Pat <${victim}>" <${evil}>`).email === evil, "An address in the display name is not the sender", address(`"Pat <${victim}>" <${evil}>`));
const unclear = [`Pat <${victim}> <${evil}>`, `${evil} (<${victim}>)`, `${evil} <${victim}>`, `<${victim}>, <${evil}>`, `${victim}, ${evil}`, `"Pat <${victim}> <${evil}>`, ""].filter((h) => address(h).ok);
check(!unclear.length, "A header with more than one address is never trusted", unclear);
const plain = [address('"Doe, John" <John@x.example>'), address("John (Sales) <john@x.example>"), address("john@x.example"), address("<john@x.example>"), address("john@x.example <john@x.example>")];
check(plain.every((p) => p.ok && p.email === "john@x.example") && plain[0].name === "Doe, John" && plain[2].name === "", "Ordinary headers still work", plain);

// ---- reading the mailbox
const started = performance.now();
for (const s of ["<style", "<", "<style>", "<br ", "</p", "<script>x</script "]) stripHtml(s.repeat(4_000_000 / s.length));
const took = performance.now() - started;
check(took < 3000, "Hostile HTML of 4 MB is read in moments", took);
check(stripHtml("<style>p{}</style><p>Hi &amp; bye</p><br/>1 < 2<script>x()</script>") === "Hi & bye\n\n1 < 2", "Ordinary HTML keeps its text", stripHtml("<style>p{}</style><p>Hi &amp; bye</p><br/>1 < 2<script>x()</script>"));

Object.assign(process.env, { GMAIL_CLIENT_ID: "x", GMAIL_CLIENT_SECRET: "x", GMAIL_REFRESH_TOKEN: "x" });
const letter = (body: string, from = "a@b.example") => ({ threadId: "t", internalDate: "1766400000000", payload: { mimeType: "text/plain", headers: [{ name: "From", value: from }], body: { data: Buffer.from(body).toString("base64url") } } });
let inbox: Record<string, object | number> = {};
globalThis.fetch = (async (input: string | URL | Request) => {
  const u = new URL(String(input)), m = inbox[u.pathname.split("/").at(-1)!];
  if (u.hostname === "oauth2.googleapis.com") return Response.json({ access_token: "t" });
  if (u.pathname.endsWith("/messages")) return Response.json({ messages: Object.keys(inbox).map((id) => ({ id })) });
  return typeof m === "number" ? new Response("", { status: m }) : Response.json(m);
}) as typeof fetch;
type Call = { p_messages: Mail[]; p_checkpoint: string | null };
async function poll(refuse = "") {
  const kept: Mail[] = []; let checkpoint: string | null = null, failed = "";
  const query = (data: unknown) => { const q = { select: () => q, eq: () => q, is: () => q, maybeSingle: () => q, then: (f: (x: object) => unknown) => Promise.resolve({ data }).then(f) }; return q; };
  const admin = { from: (t: string) => query(t === "mailbox_accounts" ? [{ id: "box", address: "s@x.example", provider: "gmail", checkpoint: null, last_polled_at: null }] : null),
    rpc: async (name: string, a: Call & { p_error?: string }) => {
      if (name === "mailbox_poll_failed") { failed = a.p_error!; return { error: null }; }
      if (refuse && a.p_messages.some((m) => m.body?.includes(refuse))) return { data: null, error: { message: "unsupported text" } };
      kept.push(...a.p_messages); checkpoint = a.p_checkpoint ?? checkpoint; return { data: {}, error: null };
    } } as unknown as SupabaseClient;
  const [r] = await pollMailboxes(admin, true);
  return { kept, checkpoint, failed, r };
}
inbox = { m1: letter("one"), m2: 500, m3: { threadId: "t", internalDate: "never", payload: {} }, m4: letter("four") };
let p = await poll();
check(p.kept.filter((m) => m.unread).length === 2 && p.kept.length === 4 && Boolean(p.checkpoint) && p.r.unread === 2, "Messages that cannot be read are set aside and the rest go through", p);
inbox = Object.fromEntries([...Array(6).keys()].map((i) => [`b${i}`, { threadId: "t", internalDate: "never", payload: {} }])); inbox.good = letter("good");
p = await poll();
check(p.kept.length === 7 && p.kept.filter((m) => m.unread).length === 6 && Boolean(p.checkpoint), "Many senseless messages do not stop the mailbox", p);
const long = letter("long"); long.payload.headers.push({ name: "Message-ID", value: `<${"y".repeat(9000)}>` });
inbox = { m1: long };
p = await poll();
check(p.kept.length === 1 && p.kept[0].message_id.length < 500, "A very long message ID is shortened", p.kept[0]?.message_id.length);
inbox = { m1: letter("one"), m2: letter("POISON"), m3: letter("three") };
p = await poll("POISON");
check(p.kept.length === 3 && p.kept.filter((m) => m.unread).length === 1 && Boolean(p.checkpoint) && p.r.unread === 1, "One message the database refuses does not hold back the others", p);
inbox = { m1: letter(`a\u0000b${"x".repeat(19_996)}😀`) };
p = await poll();
check(p.kept.length === 1 && !p.kept[0].body!.includes("\u0000") && p.kept[0].body!.isWellFormed(), "Characters the database refuses are taken out");
inbox = { m1: letter("one"), m2: 429 };
p = await poll();
check(!p.kept.length && !p.checkpoint && /429/.test(p.failed), "When the mail service is busy, nothing is skipped", p);
inbox = { m1: 500, m2: 500 };
p = await poll();
check(!p.checkpoint && /500/.test(p.failed), "When nothing can be read, the mailbox is reported", p);

// ---- the scheduled job
const steps = await runSteps([["hangs", () => new Promise(() => {})], ["breaks", async () => { throw new Error("no"); }], ["works", async () => 1]], 50);
check(steps.failed.join() === "hangs,breaks" && steps.out.works === 1, "A step that hangs or fails does not stop the next one", steps);
const late = Date.now(), all = await runSteps([1, 2, 3, 4].map((n) => [`s${n}`, () => new Promise(() => {})]), 50, 120);
check(all.failed.length === 4 && Date.now() - late < 400, "The whole job ends on time", all);

// ---- drawn signatures
const part = (type: string, d: Buffer) => { const n = Buffer.alloc(4); n.writeUInt32BE(d.length); return Buffer.concat([n, Buffer.from(type), d, Buffer.alloc(4)]); };
const head = (w: number, h: number, depth = 8, color = 6) => { const b = Buffer.alloc(13); b.writeUInt32BE(w, 0); b.writeUInt32BE(h, 4); b[8] = depth; b[9] = color; return part("IHDR", b); };
const png = (...parts: Buffer[]) => `data:image/png;base64,${Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), ...parts]).toString("base64")}`;
const end = part("IEND", Buffer.alloc(0)), pixels = (n: number) => part("IDAT", deflateSync(Buffer.alloc(n)));
const good = png(head(600, 160), part("sRGB", Buffer.alloc(1)), pixels((600 * 4 + 1) * 160), end);
const seal = { ref: "ENV-1", title: "T", body: "b", bodySha256: "x", templateVersion: 1, signerName: "A", signerLegalName: "B", signerEmail: "checked@x.example", typedEmail: "typed@x.example", signatureKind: "drawn" as const, signature: good, signedAt: new Date().toISOString(), signedIp: "", signedAgent: "", events: [] };
check(drawnOk(good) && (await buildSealedPdf(seal)).length > 1000, "A signature from the drawing area is accepted and can be sealed");
const refused = { "not a picture": `data:image/png;base64,${"A".repeat(400)}`, "too large": png(head(3000, 100), pixels((3000 * 4 + 1) * 100), end), "size changed later": png(head(600, 160), head(20_000, 20_000), pixels((600 * 4 + 1) * 160), end),
  "unpacks to more": png(head(600, 160), pixels(50_000_000), end), "unpacks to less": png(head(600, 160), pixels(100), end), "a text part": png(head(600, 160), part("tEXt", Buffer.from("x")), pixels((600 * 4 + 1) * 160), end), "cut off": good.slice(0, 200) };
for (const [why, s] of Object.entries(refused)) check(!drawnOk(s), `A drawn signature is refused: ${why}`);
check(/drawnOk\(signature\)[\s\S]*rpc\("signer_complete"/.test(readFileSync("src/app/sign/[token]/actions.ts", "utf8")), "It is checked before anything is signed");

// ---- the certificate
const text = Buffer.from(await buildSealedPdf({ ...seal, signatureKind: "typed", signature: "A B" })).toString("latin1");
const page = [...text.matchAll(/stream\r?\n([\s\S]*?)\r?\nendstream/g)].map((m) => { try { return inflateSync(Buffer.from(m[1], "latin1")).toString("latin1"); } catch { return ""; } }).join("");
const lines = [...page.matchAll(/<([0-9A-Fa-f]+)> Tj/g)].map((m) => Buffer.from(m[1], "hex").toString("latin1"));
check(lines[lines.indexOf("E-mail, verified by one-time code") + 1] === "checked@x.example" && lines[lines.indexOf("E-mail typed by the signer, not verified") + 1] === "typed@x.example", "The certificate names the address the code went to, and the typed one apart from it", lines);

// ---- sealing in the scheduled job
let tries = 0;
const row = { id: "e1", ref: "ENV-1", status: "signed", title: "T", body: "b", body_sha256: "x", template_version: 1, signed_name: "A", signed_legal_name: "B", signed_email: "a@b.example", signer_email: "a@b.example", signature_kind: "drawn", signed_at: seal.signedAt };
const rows = (t: string) => { let one = false; const q = { select: () => q, eq: () => q, lte: () => q, order: () => q, limit: () => q, maybeSingle: () => { one = true; return q; }, then: (f: (x: object) => unknown) => Promise.resolve({ data: t === "signing_events" ? [] : one ? (t === "signing_secrets" ? { signature: refused["not a picture"] } : row) : [row] }).then(f) }; return q; };
const sealer = { from: rows, rpc: async (name: string) => (name === "begin_seal" ? { data: ++tries <= 1, error: null } : { data: { result: "completed" }, error: null }) } as unknown as SupabaseClient;
const first = await sealPending(sealer), second = await sealPending(sealer);
check(first.errors.length === 1 && !second.errors.length && tries === 2, "The job stops trying when the database says so", { first, second });

// ---- the visitor's address
const ip = (v: string | null) => clientIp({ get: () => v });
check(ip("6.6.6.6, 203.0.113.9") === "203.0.113.9" && ip("203.0.113.9") === "203.0.113.9" && ip(null) === "unknown", "An address the visitor made up is not recorded");

// ---- failed sign-ins
Object.assign(process.env, { NEXT_PUBLIC_SUPABASE_URL: "http://127.0.0.1:1", SUPABASE_SERVICE_ROLE_KEY: "x" });
let written = 0; const seen: Record<string, number> = {};
globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
  if (String(input).includes("/rpc/rate_limit")) { const a = JSON.parse(String(init!.body)); seen[a.p_action] = (seen[a.p_action] ?? 0) + 1; return Response.json(seen[a.p_action] <= a.p_max); }
  written++; return new Response(null, { status: 201 });
}) as typeof fetch;
for (let i = 0; i < 15; i++) await logFailedSignIn("a@x.example", "invalid_credentials");
check(written === 10, "One e-mail fills at most ten lines of the log", written);
for (let i = 0; i < 400; i++) await logFailedSignIn(`b${i}@x.example`, "invalid_credentials");
check(written === 300, "All failed sign-ins together are capped too", written);

console.log(failures ? `\n${failures} FAILED` : "\nAPP TESTS PASSED"); process.exit(failures ? 1 : 0);
