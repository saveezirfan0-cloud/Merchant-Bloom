/**
 * Launch smoke and acceptance test, on synthetic data.
 *   BASE_URL=http://localhost:3000 node tests/e2e/launch.mjs   (fresh seed, demo users, seed-launch.sql)
 * Part 1: every screen against every role, on a desktop and a phone width. Part 2: the main workflows.
 */
import { chromium } from "playwright";
import { execFileSync } from "node:child_process";
import { mkdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const BASE = process.env.BASE_URL || "http://localhost:3000";
const PASSWORD = process.env.DEMO_PASSWORD || "BloomDemo!2026";
const shots = join(root, "docs", "screenshots", "launch");
mkdirSync(shots, { recursive: true });
const PART = process.argv[2] ?? "all";

let failures = 0;
const check = (ok, msg, detail) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok || !detail ? "" : ` (${detail})`}`); if (!ok) failures++; return ok; };
const DB = process.env.DATABASE_URL || "postgresql://postgres:postgres@127.0.0.1:54322/postgres"; // local test database only
const sql = async (q) => execFileSync("psql", [DB, "-X", "-A", "-t", "-c", q], { encoding: "utf8" }).trim();
const browser = await chromium.launch();

async function login(email, viewport = { width: 1440, height: 900 }) {
  const ctx = await browser.newContext({ viewport, deviceScaleFactor: 2, timezoneId: "America/New_York" });
  await ctx.addInitScript(() => { try { for (const r of ["owner", "staff", "iso", "referral", "cpa", "merchant"]) localStorage.setItem(`mb-tutorial-${r}`, "1"); } catch {} });
  const page = await ctx.newPage();
  page.on("pageerror", (e) => check(false, `Script error on ${page.url()}`, e.message));
  page.on("dialog", (d) => d.accept());
  await page.goto(`${BASE}/login`);
  await page.fill("#email", email); await page.fill("#password", PASSWORD);
  await Promise.all([page.waitForURL((u) => !u.pathname.startsWith("/login")), page.click("button[type=submit]")]);
  const close = page.getByRole("button", { name: "Close tutorial" });
  await close.waitFor({ timeout: 2500 }).catch(() => {});
  if (await close.count()) await close.click();
  return { ctx, page };
}

const OWNER = ["/daily", "/profit", "/tasks/team", "/compare", "/schedule-audit", "/replay", "/portfolios", "/locations", "/overview", "/users", "/settings"];
const TEAM = ["/my-day", "/cases", "/tasks", "/meetings", "/leads", "/approvals", "/questions", "/imports", "/exceptions", "/rules", "/items", "/money", "/payouts", "/my-commissions", "/signing", "/signing/new", "/vault", "/agreements", "/pricing", "/partners", "/processors", "/connections", "/mailbox", "/activity", "/continuity", "/migration", "/audit"];
const BOOK = ["/dashboard", "/merchants", "/residuals", "/statements", "/search"];
const ALL = [...OWNER, ...TEAM, ...BOOK, "/cpa", "/submit-lead", "/portal", "/referrals"];
const ACCESS = {
  "owner.demo@example.com": [...OWNER, ...TEAM, ...BOOK, "/cpa"], "staff.demo@example.com": [...TEAM, ...BOOK], "iso.alpha.demo@example.com": [...BOOK, "/submit-lead"],
  "referral.demo@example.com": ["/referrals", "/submit-lead"], "cpa.demo@example.com": ["/cpa"], "merchant.demo@example.com": ["/portal"],
};

if (PART !== "2") for (const [email, allowed] of Object.entries(ACCESS)) {
  const who = email.split(".demo")[0], { ctx, page } = await login(email);
  const opened = [], refused = [];
  for (const path of ALL) {
    const res = await page.goto(`${BASE}${path}`), at = new URL(page.url()).pathname, ok = res.status() === 200 && at === path && (await page.locator("h1").count()) > 0;
    const broken = await page.getByText(/Application error|Something went wrong/i).count();
    if (allowed.includes(path)) { if (!ok || broken) check(false, `${who} opens ${path}`, `status ${res.status()} at ${at}`); else opened.push(path); }
    else if (at === path) check(false, `${who} is refused ${path}`); else refused.push(path);
    if (allowed.includes(path) && ["owner", "cpa", "merchant", "iso.alpha", "referral"].includes(who)) await page.screenshot({ path: join(shots, `${who.replace(".", "-")}${path.replaceAll("/", "-")}.png`), fullPage: true });
  }
  check(opened.length === allowed.length, `${who} opens all ${allowed.length} of its screens`); check(refused.length === ALL.length - allowed.length, `${who} is refused the other ${ALL.length - allowed.length}`);
  await page.setViewportSize({ width: 390, height: 844 });
  const wide = [];
  for (const path of allowed) { await page.goto(`${BASE}${path}`); const over = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth); if (over > 1) wide.push(`${path} +${over}px`); }
  check(!wide.length, `${who} screens fit a phone`, wide.join(", "));
  await ctx.close();
}

if (PART !== "1") {
  const { PDFDocument, StandardFonts } = await import("pdf-lib");
  const form = (page, button) => page.locator("form", { has: page.getByRole("button", { name: button, exact: true }) }).first();
  const press = async (page, button, fill = {}) => {
    const f = form(page, button);
    for (const [k, v] of Object.entries(fill)) { const el = f.locator(`[name="${k}"]`).first(); if ((await el.evaluate((e) => e.tagName)) === "SELECT") await el.selectOption(typeof v === "object" ? v : { label: v }); else if (v === true) await el.check(); else await el.fill(v); }
    await f.getByRole("button", { name: button, exact: true }).click();
  };
  const sees = async (page, text, msg) => check(await page.getByText(text).first().waitFor({ timeout: 12000 }).then(() => true, () => false), msg, `did not see ${text}`);
  const stamp = Date.now().toString().slice(-6);
  const staff = await login("staff.demo@example.com"), owner = await login("owner.demo@example.com");
  const S = staff.page, O = owner.page;

  // X-signing: staff prepares, owner approves the exact text, signer proves the e-mail, sealed PDF lands in the vault.
  await S.goto(`${BASE}/leads`); await S.getByRole("link", { name: /Peregrine Deli/ }).first().click(); await S.getByRole("link", { name: "Prepare agreement" }).click();
  await S.waitForURL(/signing\/new/); await S.locator('main select[name="template"], select[name="template"]').first().selectOption({ index: 1 }).catch(() => {}); await S.locator("form", { has: S.locator('[name="template"]') }).getByRole("button").click();
  await S.waitForURL(/template=/);
  await press(S, "Create draft", { f_signer_name: "Pat Peregrine", f_legal_name: "Peregrine Deli LLC", f_signer_email: "pat@example.com" });
  await S.waitForURL(/signing\/[0-9a-f-]{36}/); const envUrl = S.url();
  check(!(await S.getByRole("button", { name: "Approve and send" }).count()), "Signing: staff cannot approve");
  await press(S, "Send to the owner for approval"); await sees(S, /pending approval/i, "Signing: waits for the owner");
  await O.goto(envUrl); await press(O, "Approve and send"); await sees(O, /Approved and sent|^sent$/i, "Signing: owner approves and sends");
  const link = await sql("select body from public.outbox_messages where kind like 'sign%' or subject ilike '%sign%' order by id desc limit 1"); const url = /https?:\/\/\S+\/sign\/\S+/.exec(link)?.[0];
  if (check(Boolean(url), "Signing: a private link was issued", link.slice(0, 80))) {
    const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2 }), P = await ctx.newPage();
    await P.goto(url); check(!(await P.getByText("1. Services.").count()), "Signing: the text is hidden until the code is entered");
    await P.getByRole("button", { name: "Send me a code" }).click(); await P.getByText("We sent a 6-digit code").waitFor();
    await P.locator('[name="code"]').fill("000000"); await P.locator("form", { has: P.locator('[name="code"]') }).getByRole("button").click();
    await sees(P, /code|incorrect|wrong/i, "Signing: a wrong code is refused"); check(!(await P.getByText("1. Services.").count()), "Signing: still hidden after a wrong code");
    await P.waitForTimeout(500); const code = /\b\d{6}\b/.exec(await sql("select body from public.outbox_messages order by id desc limit 1"))?.[0];
    await P.locator('[name="code"]').fill(code ?? ""); await P.locator("form", { has: P.locator('[name="code"]') }).getByRole("button").click();
    await sees(P, "1. Services.", "Signing: the right code opens the agreement");
    await P.fill('[name="name"]', "Pat Peregrine"); await P.fill('[name="legal_name"]', "Peregrine Deli LLC"); await P.fill('[name="email"]', "pat@example.com"); await P.fill('[name="typed"]', "Pat Peregrine"); await P.check('[name="consent"]');
    await P.screenshot({ path: join(shots, "signer-phone.png"), fullPage: true });
    await P.getByRole("button", { name: "Sign agreement" }).click(); await sees(P, "Signed. Thank you.", "Signing: signed on a phone");
    await P.goto(url); check(!(await P.getByRole("button", { name: "Sign agreement" }).count()), "Signing: the link cannot be used to sign twice"); await ctx.close();
    await O.goto(envUrl); await sees(O, /^completed$/i, "Signing: completed with a sealed copy");
    const pdf = await O.request.get(`${BASE}/api/vault/${await sql(`select vault_document_id from public.signing_envelopes where id = '${envUrl.split("/").pop()}'`)}`);
    check(pdf.status() === 200 && (await pdf.body()).subarray(0, 5).toString() === "%PDF-", "Vault: owner opens the sealed PDF");
    const no = await S.request.get(pdf.url()); check(no.status() === 403 || no.status() === 404, "Vault: staff without permission is refused", String(no.status()));
  }
  // Vault upload is encrypted at rest.
  await S.goto(`${BASE}/vault`); await S.setInputFiles('input[name="file"]', { name: "w9.png", mimeType: "image/png", buffer: Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==", "base64") });
  await press(S, "Encrypt and store", { party: { index: 1 }, kind: "W-9" }); await sees(S, /stored|encrypted|added/i, "Vault: staff adds a document");
  await S.setInputFiles('input[name="file"]', { name: "x.png", mimeType: "image/png", buffer: Buffer.from("<script>alert(1)</script>") }); await press(S, "Encrypt and store", { party: { index: 1 } }); await sees(S, /PDF, PNG or JPEG|not a/i, "Vault: a disguised file is refused");

  // N16 / F: mailbox repeat gives one case.
  await S.goto(`${BASE}/mailbox`); for (let i = 0; i < 2; i++) { await press(S, "Receive message", { from_email: "unknown.person@example.com", subject: `Terminal offline ${stamp}`, body: "Our terminal is offline.", message_id: `e2e-${stamp}` }); await S.waitForTimeout(1500); }
  check((await sql(`select count(*) from public.cases where subject = 'Terminal offline ${stamp}'`)) === "1", "Mailbox: the same message twice makes one case");
  await S.goto(`${BASE}/cases`); await sees(S, `Terminal offline ${stamp}`, "Mailbox: the case is on the list");

  // C4e: a note becomes a task only after confirmation.
  await S.goto(`${BASE}/my-day`); const before = await sql("select count(*) from public.tasks"); await S.fill('[name="transcript"]', `Call Harbor Books about form ${stamp} tomorrow`); await S.getByRole("button", { name: "Propose a task" }).click(); await S.waitForTimeout(2000);
  check((await sql("select count(*) from public.tasks")) === before, "Voice note: nothing is created before confirmation"); await S.reload();
  await S.getByRole("button", { name: /Create task|Confirm/ }).first().click(); await S.waitForTimeout(2000); check((await sql(`select count(*) from public.tasks where title ilike '%${stamp}%' and due_on is not null`)) === "1", "Voice note: confirmed note becomes one dated task");

  // N26/N28/N29/N35/N45: comparison, with the network off.
  await O.goto(`${BASE}/compare`); await O.waitForLoadState("networkidle"); await owner.ctx.setOffline(true);
  const lab = (l, n = 0) => O.locator("label", { hasText: l }).nth(n).locator("input").first();
  await lab("Volume ($)").fill("100000"); await lab("Items").fill("2000"); await lab("Collected from the merchant").fill("800");
  await lab("% of volume", 0).fill("0.20"); await lab("$ per item", 0).fill("0.05"); await lab("$ per month", 0).fill("20"); await lab("Company share %", 0).fill("80");
  await lab("% of volume", 1).fill("0.15"); await lab("$ per item", 1).fill("0.075"); await lab("$ per month", 1).fill("0"); await lab("Company share %", 1).fill("75");
  const co = async () => (await O.locator("[data-company]").allTextContents()).join(" / ");
  check((await co()) === "$384.00 / $375.00", "Compare, offline: 384 against 375", await co()); check(/Schedule A leads by \$9\.00/.test(await O.locator("[data-winner]").innerText()), "Compare: first leads by 9");
  await lab("Returns").fill("10"); check(/No winner yet/.test(await O.locator("[data-winner]").innerText()), "Compare: a missing return fee means no winner");
  await lab("$ per return", 0).fill("5"); await O.getByLabel("Returns are billed").nth(1).uncheck(); check((await co()) === "$344.00 / $375.00" && /Schedule B leads by \$31\.00/.test(await O.locator("[data-winner]").innerText()), "Compare: with returns the second leads by 31", await co());
  await O.locator("label", { hasText: "Save as" }).locator("input").fill(`E2E ${stamp}`); await owner.ctx.setOffline(false); await O.getByRole("button", { name: "Save comparison" }).click(); await sees(O, "Saved.", "Compare: saved once back online");

  // N44: PDFs, one with text and one scanned, read locally.
  const lines = ["Processing Schedule A", "Effective date: 01/01/2027", "Discount rate: 0.20% of volume", "Transaction fee: $0.05", "Monthly fee: $20.00", "Revenue share: 80%"];
  const mk = async (draw) => { const d = await PDFDocument.create(); const p = d.addPage([612, 792]); await draw(d, p); return Buffer.from(await d.save()); };
  const text = await mk(async (d, p) => { const f = await d.embedFont(StandardFonts.Helvetica); lines.forEach((l, i) => p.drawText(l, { x: 60, y: 700 - i * 30, size: 16, font: f })); });
  const tmp = await owner.ctx.newPage(); await tmp.setContent(`<body style="margin:40px;font:32px Arial;background:#fff">${lines.map((l) => `<p>${l}</p>`).join("")}</body>`); const png = await tmp.screenshot(); await tmp.close();
  const scan = await mk(async (d, p) => { const im = await d.embedPng(png); p.drawImage(im, { x: 20, y: 300, width: 570, height: 570 * im.height / im.width }); });
  const external = []; O.on("request", (r) => { if (!r.url().startsWith(BASE) && !/^(blob|data):/.test(r.url())) external.push(r.url()); });
  for (const [name, buffer] of [["text", text], ["scanned", scan]]) {
    await O.goto(`${BASE}/compare`); await O.setInputFiles('input[accept="application/pdf"]', { name: `${name}-${stamp}.pdf`, mimeType: "application/pdf", buffer }); await O.getByRole("button", { name: "Read the PDF" }).click();
    if (!check(await O.waitForURL(/compare\/pdf\//, { timeout: 90000 }).then(() => true, () => false), `PDF (${name}): read in the browser`, await O.locator("main").innerText().then((x) => x.slice(-300)))) continue;
    const v = async (k) => O.locator(`[name="v_${k}"]`).inputValue(); const got = [await v("pct"), await v("per_item"), await v("monthly"), await v("company_share")].map(Number).join(",");
    check(got === "0.2,0.05,20,80", `PDF (${name}): values found with their source`, got); await sees(O, /1 term\(s\) not found/, `PDF (${name}): the missing return fee is listed`);
    await O.getByRole("button", { name: "All values checked" }).click(); await sees(O, /Check every value first/, `PDF (${name}): cannot be used before every value is checked`);
  }
  check(!external.length, "PDF: nothing was sent outside the CRM", external[0]);

  // C6: partner lead waits; merchant request reaches the team.
  const R = await login("referral.demo@example.com"); await R.page.goto(`${BASE}/submit-lead`); await press(R.page, "Submit lead", { dba: `Finch Bakery ${stamp}`, email: "finch@example.com" }); await sees(R.page, /Received as R-/, "Partner form: lead received"); await R.ctx.close();
  await S.goto(`${BASE}/leads`); await sees(S, `Finch Bakery ${stamp}`, "Partner form: the team sees it, waiting for review");
  const M = await login("merchant.demo@example.com"); await M.page.goto(`${BASE}/portal`); await press(M.page, "Send", { subject: `Paper rolls ${stamp}`, body: "We need paper." }); await sees(M.page, /Your reference is/, "Merchant portal: request sent"); check(!/residual|split|payout/i.test(await M.page.locator("main").innerText()), "Merchant portal: no residual or split figures"); await M.ctx.close();
  await S.goto(`${BASE}/cases`); await sees(S, `Paper rolls ${stamp}`, "Merchant portal: the request is a case");

  // Scheduled job: refuses strangers, runs with the secret.
  check((await O.request.post(`${BASE}/api/cron/tick`)).status() === 401, "Scheduled job: refused without the secret");
  if (process.env.CRON_SECRET) { const r = await O.request.post(`${BASE}/api/cron/tick`, { headers: { Authorization: `Bearer ${process.env.CRON_SECRET}` } }); check(r.status() === 200, "Scheduled job: all steps ran", await r.text()); }
  // Contract check: expected, statement and deposit; an open gap is settled with a note.
  // The first month nobody has checked yet, so the suite can run again on the same data.
  const harbor = O.locator("tr", { hasText: "Harbor Pay" }).filter({ hasText: "Enter contract figures" });
  for (const m of ["2026-09", "2026-08", "2026-07", "2026-06"]) { await O.goto(`${BASE}/money?period=${m}`); await O.getByText("Contract check").first().waitFor(); if (await harbor.count()) break; }
  if (!(await harbor.count())) {   // all demo months are used: add an older one
    const m = await sql("select (min(period) - interval '1 month')::date from residual_lines where mid = '841000008560'");
    await sql(`select import_statement('harbor-${m}.csv', md5('${m}') || md5('h${m}'), 'Harbor Pay', '${m}', '[{"mid":"841000008560","source_line_id":"T-${m}","amount":500}]', '{"partial":true}'); select set_config('request.jwt.claims', json_build_object('sub', id, 'role', 'authenticated', 'aal', 'aal2')::text, true) from profiles where email = 'owner.demo@example.com'; select publish_period((select id from processors where name = 'Harbor Pay'), '${m}')`);
    await O.goto(`${BASE}/money?period=${m.slice(0, 7)}`); await harbor.waitFor();
  }
  check(/unverified/.test(await harbor.innerText()), "Contract check: a statement alone stays unverified");
  await harbor.getByText("Enter contract figures").click(); await harbor.locator("[name=fees]").fill("21000"); await harbor.locator("[name=costs]").fill("1000"); await harbor.locator("[name=company_pct]").fill("70"); await harbor.locator("[name=parent_pct]").fill("85"); await harbor.locator("[name=evidence]").fill("Contract test fee report");
  await harbor.getByRole("button", { name: "Save" }).click(); const row = O.locator("tr", { hasText: "Contract test fee report" }); await row.waitFor();
  check(/\$14,000\.00/.test(await row.innerText()) && /override \$3,000\.00/.test(await row.innerText()) && /gap/.test(await row.innerText()), "Contract check: 70% of 20,000 is 14,000, override 3,000, gap open", await row.innerText());
  await row.locator("[name=note]").fill("Checked with the payer"); await row.getByRole("button", { name: "Settle" }).click(); await row.getByText("settled").waitFor(); check(true, "Contract check: settled with a note");
  // An accepted schedule against the first bill.
  await O.goto(`${BASE}/compare`); await O.locator("a[href*='open=']").first().click(); await O.getByText("Check the first bills").waitFor(); const bill = O.locator("form", { has: O.getByRole("button", { name: "Check bill" }) });
  const done = await O.locator("tr", { hasText: "bill, page 2" }).count(), billRef = `Test ${done + 1} bill, page 2`;
  await bill.locator("[name=schedule]").selectOption({ index: 1 }); await bill.locator("[name=month]").fill(new Date(Date.UTC(2026, 9 - done, 1)).toISOString().slice(0, 7)); await bill.locator("[name=volume]").fill("100000"); await bill.locator("[name=items]").fill("2000"); await bill.locator("[name=billed]").fill("360"); await bill.locator("[name=bill_ref]").fill(billRef);
  await bill.getByRole("button", { name: "Check bill" }).click(); await O.getByText(/The bill (is \$\d|matches)/).waitFor(); check(/\$360\.00/.test(await O.locator("tr", { hasText: billRef }).innerText()), "Bill check: the first bill is compared with the accepted schedule", await O.locator("tr", { hasText: billRef }).innerText());
  // Partner share on the reference cost, and pooled volume.
  await O.goto(`${BASE}/pricing`); await O.getByText("Partner share on the reference cost").first().click(); await O.getByRole("button", { name: "Work out" }).first().click(); await O.getByText(/Partner \$424\.00/).waitFor();
  check(/Company \$1,876\.00/.test(await O.getByText(/Partner \$424\.00/).innerText()), "Pricing: partner 424, company 1,876 with the saving");
  await S.goto(`${BASE}/pricing`); check(!/Standard tiered|Pooled volume|Saving/i.test(await S.locator("main").innerText()), "Pricing: staff do not see the owner's real tiers or savings");
  // An employee paid as the referrer; the fixed payment first.
  await O.goto(`${BASE}/rules`); const pv = O.locator("form", { has: O.getByRole("button", { name: "Preview" }) }); await pv.locator("[name=amount]").fill("5600"); await pv.locator("[name=items]").fill("2800");
  const iso = await pv.locator("[name=payee_1] option", { hasText: "ISO" }).first().getAttribute("value"), ref = await pv.locator("[name=payee_3] option", { hasText: "Staff as referrer" }).first().getAttribute("value");
  for (const [i, who, n, basis] of [[1, iso, "0.40", "per_item"], [2, iso, "25", "remainder"], [3, ref, "10", "after_fixed"]]) { await pv.locator(`[name=payee_${i}]`).selectOption(who); await pv.locator(`[name=pct_${i}]`).fill(n); await pv.locator(`[name=basis_${i}]`).selectOption(basis); }
  await pv.getByRole("button", { name: "Preview" }).click(); await O.getByText(/House keeps/).waitFor(); check(/House keeps \$2,912\.00/.test(await O.getByText(/House keeps/).innerText()), "Rules: 5,600 less 1,120, 1,120 and 448 leaves 2,912", await O.getByText(/House keeps/).innerText());
  // Buying a portfolio: only verified income with a transfer right counts, and nothing reaches the live list.
  const accounts = await sql("select count(*) from merchants"), deal = `Deal ${Date.now()}`;
  await O.goto(`${BASE}/portfolios`); await O.locator("[name=name]").fill(deal); await O.locator("[name=asking_price]").fill("6000"); await O.locator("form", { has: O.locator("[name=asking_price]") }).locator("button[type=submit], button:not([type])").last().click();
  await O.getByRole("link", { name: deal }).first().click().catch(() => {}); await O.getByText("Import the seller's list").first().waitFor();
  await O.locator("[name=file]").setInputFiles({ name: "seller.csv", mimeType: "text/csv", buffer: Buffer.from("MID,DBA name,Monthly residual\n77001,Good Shop,100\n77002,No Proof,200\n77003,No Right,300\n") }); await O.getByRole("button", { name: "Import" }).click(); await O.getByText("77003").waitFor();
  for (const [mid, v, r] of [["77001", 1, 1], ["77002", 0, 1], ["77003", 1, 0]]) { const row = O.locator("tr", { hasText: mid }); await row.locator("[name=evidence]").fill("Statement"); await row.locator("[name=verified]").setChecked(!!v); await row.locator("[name=transfer_right]").setChecked(!!r); await row.getByRole("button", { name: "Save" }).click(); await O.waitForTimeout(700); }
  await O.reload(); const stats = await O.locator("main").innerText(); check(/Seller's stated income\s+\$600\.00/i.test(stats) && /Income that counts\s+\$100\.00/i.test(stats) && /Left out\s+\$500\.00/i.test(stats), "Portfolio: 600 stated, only the verified and transferable 100 counts", stats.slice(0, 300));
  check(await sql("select count(*) from merchants") === accounts, "Portfolio: nothing was added to the live accounts");
  // Two people on one computer: the second sees nothing of the first.
  { const { ctx, page } = await login("owner.demo@example.com"); await page.goto(`${BASE}/profit`); await page.locator("h1").first().waitFor(); const res = await page.request.get(`${BASE}/profit`); check(/no-store/.test(res.headers()["cache-control"] ?? ""), "Shared computer: private pages are not kept by the browser", res.headers()["cache-control"]);
    await page.getByRole("button", { name: "Sign out" }).first().click(); await page.waitForURL(/login/); await page.goBack().catch(() => {}); await page.waitForTimeout(800); check(!/Owner net|Retained/i.test(await page.locator("body").innerText()), "Shared computer: the back button shows nothing after signing out");
    await page.goto(`${BASE}/login`); await page.fill("#email", "staff.demo@example.com"); await page.fill("#password", PASSWORD); await Promise.all([page.waitForURL((u) => !u.pathname.startsWith("/login")), page.click("button[type=submit]")]);
    await page.goto(`${BASE}/profit`); check(new URL(page.url()).pathname !== "/profit", "Shared computer: the next person is refused the owner's page"); check((await page.request.get(`${BASE}/api/export/residuals`)).status() === 403, "Shared computer: and the owner's export"); check(Number(await sql("select count(*) from public.audit_log where action = 'access_denied' and new_data->>'reason' like 'export:%'")) >= 1, "Shared computer: the refused export is in the log"); await ctx.close(); }
  // Calendar feed.
  await S.goto(`${BASE}/my-day`); await S.getByRole("button", { name: /feed/ }).click(); await S.getByText(/shown once/).waitFor(); const feed = /https?:\/\/\S+\/api\/calendar\/[\w-]+/.exec(await S.getByText(/shown once/).innerText())[0];
  const ics = await (await fetch(feed)).text(); check(ics.startsWith("BEGIN:VCALENDAR") && ics.includes("Terminal training"), "Calendar: the feed lists the meetings"); check((await fetch(`${feed}x`)).status === 404, "Calendar: a wrong address gives nothing");
  // Exports.
  const C = await login("cpa.demo@example.com"); const csv = await C.page.request.get(`${BASE}/api/export/cpa?from=2026-10&to=2026-12`); check(csv.status() === 200 && (await csv.text()).includes("Support salary"), "Accountant: CSV downloads"); check((await C.page.request.get(`${BASE}/api/export/residuals`)).status() === 403, "Accountant: cannot download residuals"); await C.ctx.close();
  check((await S.request.get(`${BASE}/api/export/cpa`)).status() === 403, "Staff: cannot download the accounting export");
}

await browser.close();
console.log(failures ? `\n${failures} FAILED` : "\nALL LAUNCH CHECKS PASSED");
process.exit(failures ? 1 : 0);
