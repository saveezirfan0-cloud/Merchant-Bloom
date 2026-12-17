/**
 * End-to-end walkthrough of the client's acceptance tests, in a real browser.
 * Saves screenshots to docs/screenshots/.
 *
 * Prereqs: app running (npm run dev / npm start), freshly seeded DB, demo users.
 *   BASE_URL=http://localhost:3000 node tests/e2e/walkthrough.mjs
 * Requires the `playwright` package (npm i -D playwright && npx playwright install chromium).
 */
import { chromium } from "playwright";
import { mkdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const BASE = process.env.BASE_URL || "http://localhost:3000";
const PASSWORD = process.env.DEMO_PASSWORD || "BloomDemo!2026";
const shots = join(root, "docs", "screenshots");
mkdirSync(shots, { recursive: true });
const samples = join(root, "samples");

let failures = 0;
const check = (ok, msg) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}`); if (!ok) failures++; };

const browser = await chromium.launch();
async function login(email) {
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
  const page = await ctx.newPage();
  await page.goto(`${BASE}/login`);
  await page.fill("#email", email);
  await page.fill("#password", PASSWORD);
  await Promise.all([page.waitForURL(/\/dashboard/), page.click("button[type=submit]")]);
  return { ctx, page };
}
const shot = (page, name, full = false) => page.screenshot({ path: join(shots, `${name}.png`), fullPage: full });

// --- Login page --------------------------------------------------------------
{
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
  const page = await ctx.newPage();
  await page.goto(`${BASE}/merchants`);
  check(page.url().includes("/login"), "Signed-out visitor is sent to the login page");
  await shot(page, "01-login");
  await ctx.close();
}

// --- ISO Alpha ---------------------------------------------------------------
const alpha = await login("iso.alpha.demo@example.com");
await shot(alpha.page, "02-iso-alpha-dashboard");
await alpha.page.goto(`${BASE}/merchants`);
const alphaCount = await alpha.page.locator("tbody tr").count();
await shot(alpha.page, "03-iso-alpha-merchants");
const alphaMerchantHref = await alpha.page.locator("tbody tr a").first().getAttribute("href");
check(alphaCount > 0, `Alpha sees ${alphaCount} merchants`);
check(!(await alpha.page.getByRole("link", { name: "New merchant" }).count()), "Alpha has no 'New merchant' button (read-only)");
await alpha.page.goto(`${BASE}/residuals`);
const alphaLineHref = await alpha.page.locator("tbody tr a").first().getAttribute("href");
await alpha.page.goto(`${BASE}/imports`);
check(alpha.page.url().includes("/dashboard"), "Alpha opening /imports is bounced to the dashboard");

// --- ISO Beta tries Alpha's direct links -------------------------------------
const beta = await login("iso.beta.demo@example.com");
await beta.page.goto(`${BASE}/merchants`);
const betaNames = await beta.page.locator("tbody tr td:first-child a").allTextContents();
await beta.page.goto(`${BASE}${alphaMerchantHref}`);
const blocked1 = await beta.page.getByText("Record not found").count();
check(blocked1 > 0, `Beta opening Alpha's merchant link ${alphaMerchantHref} sees "Record not found"`);
await shot(beta.page, "04-iso-beta-blocked-from-alpha-merchant");
await beta.page.goto(`${BASE}${alphaLineHref}`);
check((await beta.page.getByText("Record not found").count()) > 0, "Beta opening Alpha's residual link sees \"Record not found\"");
const exportRes = await beta.page.request.get(`${BASE}/api/export/residuals`);
const exportCsv = await exportRes.text();
check(exportRes.ok() && exportCsv.split("\n").slice(1).filter(Boolean).every((l) => l.includes("Beta Merchant Services")),
  "Beta's CSV export contains only Beta residuals");
const exportAlpha = await beta.page.request.get(`${BASE}/api/export/residuals?iso=${encodeURIComponent("anything")}`);
check((await exportAlpha.text()).split("\n").slice(1).filter(Boolean).every((l) => l.includes("Beta Merchant Services")),
  "Beta can't widen the export with an ?iso= parameter");
check(betaNames.length > 0, `Beta sees ${betaNames.length} merchants of its own`);

// --- Staff: import the same file twice ----------------------------------------
const staff = await login("staff.demo@example.com");
async function importFile(file, processor, period) {
  await staff.page.goto(`${BASE}/imports`);
  await staff.page.setInputFiles("#file", join(samples, file));
  await staff.page.fill("#processor", processor);
  await staff.page.fill("#period", period);
  await staff.page.click("button:has-text('Import file')");
  await staff.page.waitForSelector("[data-import-result=done]", { timeout: 20000 });
  return staff.page.locator("[data-import-result=done]").innerText();
}
const first = await importFile("1_northline_residuals_2026-12.csv", "Northline Processing", "2026-12");
check(/Imported/.test(first) && /0\s+duplicate/.test(first), "First import of the December file succeeds");
await shot(staff.page, "05-import-first-time");
const second = await importFile("1_northline_residuals_2026-12.csv", "Northline Processing", "2026-12");
check(/Duplicate file/.test(second), "Importing the exact same file again is refused — nothing imported");
await shot(staff.page, "06-import-same-file-twice");
const third = await importFile("2_northline_residuals_2026-12_REEXPORT.csv", "Northline Processing", "2026-12");
check(/\b0 of \d+ row\(s\) added/.test(third), "A re-exported copy (different columns/format) adds 0 rows — all caught as duplicates");
await shot(staff.page, "07-import-reexport-duplicates");
const fourth = await importFile("3_harbor_residuals_2026-12_with_errors.csv", "Harbor Pay", "2026-12");
check(/1\s+row\(s\) rejected|rejected/.test(fourth), "Bad rows are rejected and reported");
await staff.page.click("text=Review import details");
await staff.page.waitForURL(/\/imports\//);
await shot(staff.page, "08-import-detail-row-notes", true);

// --- Staff: correction keeps the original --------------------------------------
await staff.page.goto(`${BASE}${alphaLineHref}`);
const originalText = await staff.page.locator("text=Original (as imported)").locator("..").innerText();
await staff.page.fill("#corrected_amount", "123.45");
await staff.page.fill("#reason", "Processor credit memo CM-2291 (demo)");
await staff.page.click("button:has-text('Record correction')");
await staff.page.waitForSelector("text=Correction recorded");
await staff.page.reload();
const afterText = await staff.page.locator("text=Original (as imported)").locator("..").innerText();
check(originalText === afterText, "Original amount is unchanged after the correction");
check((await staff.page.getByText("$123.45").count()) > 0, "Corrected amount $123.45 is now current");
await shot(staff.page, "09-correction-keeps-original", true);
await staff.page.goto(`${BASE}/audit`);
check((await staff.page.getByText("CM-2291").count()) > 0, "Correction appears in the audit log");
await shot(staff.page, "10-audit-log");
await staff.page.goto(`${BASE}/dashboard`);
await shot(staff.page, "11-staff-dashboard");
await staff.page.goto(`${BASE}/residuals`);
await shot(staff.page, "12-staff-residuals");

// --- Alpha sees the correction on its own line --------------------------------
await alpha.page.goto(`${BASE}${alphaLineHref}`);
check((await alpha.page.getByText("Processor credit memo CM-2291").count()) > 0, "Alpha sees the correction and reason on its own line");
check(!(await alpha.page.locator("#corrected_amount").count()), "Alpha has no correction form (read-only)");
await shot(alpha.page, "13-iso-alpha-sees-correction", true);

// --- Owner ---------------------------------------------------------------------
const owner = await login("owner.demo@example.com");
await owner.page.goto(`${BASE}/users`);
await shot(owner.page, "14-owner-users");
await owner.page.goto(`${BASE}/partners`);
await shot(owner.page, "15-owner-partners");

await browser.close();
console.log(failures ? `\n${failures} CHECK(S) FAILED` : "\nALL END-TO-END CHECKS PASSED");
process.exit(failures ? 1 : 0);
