/**
 * V6.6 screens on synthetic data: who can open what, script errors, phone width, then the main workflows.
 *   BASE_URL=… DATABASE_URL=… node tests/e2e/v66.mjs [access|work]   (seed, demo users, seed-launch.sql, seed-v66.sql)
 */
import { chromium } from "playwright";
import { execFileSync } from "node:child_process";
import { mkdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const BASE = process.env.BASE_URL || "http://localhost:3000", DB = process.env.DATABASE_URL || "postgresql://postgres:postgres@127.0.0.1:54322/postgres", PART = process.argv[2];
const shots = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "docs", "screenshots", "v66"); mkdirSync(shots, { recursive: true });
let failures = 0;
const check = (ok, msg, detail) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok || !detail ? "" : ` (${detail})`}`); if (!ok) failures++; return ok; };
const sql = (q) => execFileSync("psql", [DB, "-X", "-A", "-t", "-c", q], { encoding: "utf8" }).trim();
const browser = await chromium.launch();

async function login(who) {
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2, timezoneId: "America/New_York" });
  await ctx.addInitScript(() => { try { for (const r of ["owner", "staff", "iso", "referral", "cpa", "merchant"]) localStorage.setItem(`mb-tutorial-${r}`, "1"); } catch {} });
  const page = await ctx.newPage(); page.setDefaultTimeout(12000);
  page.on("pageerror", (e) => check(false, `Script error on ${page.url()}`, e.message));
  await page.goto(`${BASE}/login`); await page.fill("#email", `${who}.demo@example.com`); await page.fill("#password", process.env.DEMO_PASSWORD || "BloomDemo!2026");
  await Promise.all([page.waitForURL((u) => !u.pathname.startsWith("/login")), page.click("button[type=submit]")]);
  const close = page.getByRole("button", { name: "Close tutorial" }); await close.waitFor({ timeout: 2500 }).catch(() => {}); if (await close.count()) await close.click();
  return page;
}
const id = (q) => sql(q).split("\n")[0], cafe = id("select id from merchants where dba_name = 'Meadow Coffee House'");
const PAGES = {
  "my-day": "/my-day", inbox: "/inbox", companies: "/companies", company: `/companies/entity/${id("select id from legal_entities where legal_name like 'Meadow%(demo)'")}`, contacts: "/contacts", contact: `/contacts/${id("select id from contacts where full_name like 'Olive%'")}`, tree: "/partners/tree",
  partner: `/partners/iso/${id("select id from iso_partners order by name")}`, task: `/tasks/${id("select id from tasks where not protected order by created_at")}`, exports: "/exports", applications: "/applications", board: "/applications?view=board", application: `/applications/${id("select id from applications where dba_name like 'Kestrel%'")}`, "application-setup": "/applications/setup",
  opportunities: "/opportunities", register: "/merchants/register", merchant: `/merchants/${cafe}`, "merchant-edit": `/merchants/${cafe}/edit`, lead: `/leads/${id("select id from leads order by dba_name")}`, rates: "/rates", rate: `/rates/${id("select id from rate_schedules where side = 'merchant'")}`, performance: "/performance",
  cases: "/cases", "case-new": `/cases/new?type=technical_issue&merchant=${cafe}`, case: `/cases/${id("select id from cases where open_key = 'demo-v66-1'")}`, "case-templates": "/cases/templates", "bank-register": "/bank-register", equipment: "/equipment", device: `/equipment/${id("select id from terminals where serial = 'DEMO-T-1001'")}`,
  docusign: "/signing/docusign", package: `/signing/docusign/${id("select id from ds_envelopes")}`, "package-new": "/signing/docusign/new", "package-fill": `/signing/docusign/new?link=merchant:${cafe}&t=${id("select id from ds_templates where active")}`, "ds-templates": "/signing/docusign/templates", workbook: "/workbook", payouts: "/payouts", agreements: "/agreements", users: "/users", user: `/users/${id("select id from profiles where role = 'staff'")}`,
};
const OWNER_ONLY = ["users", "user", "performance"];

if (PART !== "work") await Promise.all(["owner", "staff", "iso.alpha", "cpa"].map(async (who) => {
  const page = await login(who), wide = [], open = [], shut = [];
  for (const [name, path] of Object.entries(PAGES)) {
    const res = await page.goto(BASE + path), at = new URL(page.url()).pathname, bad = await page.getByText(/Application error|Something went wrong/i).count(), ok = res.status() === 200 && at === path.split("?")[0] && !bad && (await page.locator("h1").count()) > 0;
    const may = who === "owner" || (who === "staff" && !OWNER_ONLY.includes(name)) || (who === "iso.alpha" && name === "merchant" && ok);
    if (may) { if (!ok) check(false, `${who} opens ${path}`, `status ${res.status()} at ${at}`); else open.push(name); } else if (ok) check(false, `${who} is refused ${path}`); else shut.push(name);
    if (may && ok && who === "owner") {
      await page.screenshot({ path: join(shots, `${name}.png`), fullPage: true });
      await page.setViewportSize({ width: 390, height: 844 }); const over = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth); if (over > 1) wide.push(`${path} +${over}px`); await page.setViewportSize({ width: 1440, height: 900 });
    }
  }
  check(open.length + shut.length === Object.keys(PAGES).length, `${who} opens ${open.length} screens and is refused ${shut.length}`); if (who === "owner") check(!wide.length, "Screens fit a phone", wide.join(", "));
}));
if (PART !== "access") {
  const form = (page, button) => page.locator("form", { has: page.getByRole("button", { name: button, exact: true, includeHidden: true }) }).first();
  const press = async (page, button, fill = {}, within) => {
    const f = within ? page.locator("form").filter({ has: page.locator(within) }).filter({ has: page.getByRole("button", { name: button, exact: true, includeHidden: true }) }).first() : form(page, button);
    await f.evaluate((x) => { for (let d = x.closest("details"); d; d = d.parentElement?.closest("details")) d.open = true; });
    for (const [k, v] of Object.entries(fill)) { const el = f.locator(`[name="${k}"]:not([type=hidden])`).first(); if ((await el.evaluate((e) => e.tagName)) === "SELECT") await el.selectOption(v); else if (v === true) await el.check(); else await el.fill(v); }
    await f.getByRole("button", { name: button, exact: true }).click();
  };
  const sees = async (page, text, msg) => check(await page.getByText(text).first().waitFor({ timeout: 9000 }).then(() => true, () => false), msg, `did not see ${text}`);
  const day = (n = 0) => new Date(Date.now() - 5 * 3_600_000 + n * 86_400_000).toISOString().slice(0, 10), tag = Date.now().toString(36);
  const staffWork = async () => {
    const page = await login("staff"), go = (p) => page.goto(BASE + p);
    await go(`/cases/new?type=technical_issue&merchant=${cafe}`); await press(page, "Open case", { subject: `Printer jam ${tag}` }); await page.waitForURL(/\/cases\/[0-9a-f-]{36}/);
    check(sql(`select count(*) from case_tasks t join cases c on c.id = t.case_id where c.subject = 'Printer jam ${tag}'`) === "4", "A new case opens with the steps of its type");
    await sees(page, "Before it can finish", "A step says what is still missing"); check(!(await page.getByText("Allow an exception").count()), "Staff cannot allow an exception");
    const boxes = () => page.locator("ol li").first().locator('button[aria-pressed="false"]'); while (await boxes().count()) { const n = await boxes().count(); await boxes().first().click(); await page.waitForFunction((k) => document.querySelectorAll('ol > li:first-child button[aria-pressed="false"]').length < k, n); }
    await press(page, "Finish step"); await sees(page, "1 of 4 finished", "The step finishes once its checks are done");
    await go(`/bank-register?merchant=${cafe}`); const bank = { holder: "Meadow Coffee Holdings LLC (demo)", bank_name: `Bank ${tag}`, last4: "9911", source: "Signed form (demo)", effective_on: day() };
    await press(page, "Save for verification", { ...bank, external_ref: "123456789012" }); await sees(page, "looks like a full account", "A full account number is refused");
    await press(page, "Save for verification", { ...bank, external_ref: "Portal, bank page" }); await sees(page, "Someone else has to verify it", "A bank change waits for a second person");
    await go(`/merchants/${cafe}`); await press(page, "Record", { serial: `E2E-${tag}`, model: "Counter 5", on: day() }, '[name="serial"]'); await sees(page, `E2E-${tag}`, "A device is installed from the account page");
    check(sql(`select string_agg(m.to_status, ',' order by m.id) from terminal_moves m join terminals t on t.id = m.terminal_id where t.serial = 'E2E-${tag}'`) === "stock,installed", "Its movements are recorded");
    await press(page, "Record", { on: day(), source: "Portal batch 9 (demo)", kind: sql(`select k from unnest(array['first_settlement','first_residual']) k where not exists (select 1 from account_milestones where merchant_id = '${cafe}' and kind = k) limit 1`) }, '[name="kind"]'); await sees(page, "Portal batch 9 (demo)", "Account activity is confirmed with its source");
    await go(`/merchants/${cafe}/edit`); const edit = page.locator("form").filter({ has: page.locator('[name="dba_name"]') }).first(); await edit.locator('[name="phone"], [name="contact_phone"]').first().fill("555-0199"); await edit.locator('button[type="submit"], button:not([type])').last().click(); await page.waitForURL((u) => !u.pathname.endsWith("/edit"), { timeout: 9000 }).catch(() => {}); await go(`/merchants/${cafe}`); await sees(page, "555-0199", "Editing an account saves");
    await go(PAGES.package); check(!(await page.getByRole("button", { name: "Approve exactly this package" }).count()), "Staff cannot approve a sensitive package");
    await go(PAGES["package-fill"]); await press(page, "Save and review", { title: `Pack ${tag}`, "d:0:legal_name": "Meadow Coffee Holdings LLC (demo)", "d:0:dba_name": "Meadow Coffee House", "d:0:tax_ref": "12-3456789" }); await page.waitForTimeout(1500);
    if (/new/.test(page.url())) await sees(page, /looks like a tax|Enter|needs|valid/i, "A tax number in a package is refused"); else await sees(page, /looks like a tax/i, "A tax number in a package blocks it");
  };
  const ownerWork = async () => {
    const page = await login("owner"), go = (p) => page.goto(BASE + p);
    sql(`update sheet_rows set state = 'changed', incoming = current || '{"Cutoff time":"9:30 PM ET"}' where row_key = 'Northline Processing'`); await go(`/workbook?source=${id("select id from sheet_sources where name = 'Processor contacts (demo)'")}`); await press(page, "Keep ours"); await page.waitForTimeout(1200); check(Number(sql("select count(*) from sheet_rows where state = 'accepted'")) >= 2, "The owner decides a workbook change");
    await go("/cases/templates?type=gift_cards#edit"); const has = await page.getByRole("button", { name: "Add a step" }).count(); if (!has) await go(`/cases/templates?type=${id("select code from case_types c where active and not exists (select 1 from case_templates t where t.type_code = c.code) order by sort")}#edit`);
    await press(page, "Add a step"); const f = form(page, "Save"); await f.locator('[name="name"]').fill(`Steps ${tag}`); await f.locator("input:not([name]):not([type=checkbox]):not([type=number])").first().fill("Call the merchant"); await f.getByRole("button", { name: "Save", exact: true }).click(); await sees(page, "Saved as a new version", "The owner writes steps for a case type");
    const payee = id("select id from iso_partners where name like 'Gamma%'"); await go("/payouts"); const card = page.locator("section,div").filter({ has: page.getByText("Gamma Card Solutions (demo)", { exact: false }) }).filter({ has: page.getByRole("button", { name: "Allow for now", includeHidden: true }) }).last();
    await card.getByText("Document rules and exceptions").click(); const x = card.locator("form").filter({ has: page.getByRole("button", { name: "Allow for now" }) }); await x.locator('[name="doc_type"]').selectOption("w9"); await x.locator('[name="expires_on"]').fill(day(30)); await x.locator('[name="reason"]').fill("Waiting for the mail"); await x.locator('[name="evidence"]').fill("Letter 5"); await x.getByRole("button", { name: "Allow for now" }).click(); await sees(page, "exception until", "A dated payout exception shows on the payee");
    check(!sql(`select array_to_string(payee_hold_reasons('iso', '${payee}'), ',')`).includes("w9"), "The exception lifts only that document"); sql(`update payee_exceptions set revoked_at = now() where payee_id = '${payee}' returning 1`);
    await go(`/rates?mode=compare`); check((await page.locator("h1").count()) > 0, "Rates and calculators open");
    await go("/applications"); await page.getByRole("link", { name: "Kestrel Coffee Cart (demo)" }).first().click(); await page.waitForURL(/applications\/[0-9a-f-]{36}/); await sees(page, /Missing|not verified/i, "An application lists what is missing");
  };
  await Promise.all([staffWork(), ownerWork()].map((w) => w.catch((e) => check(false, "Workflow stopped", e.message.slice(0, 400)))));
}
await browser.close();
console.log(failures ? `\n${failures} failure(s)` : "\nAll passed"); process.exit(failures ? 1 : 0);
