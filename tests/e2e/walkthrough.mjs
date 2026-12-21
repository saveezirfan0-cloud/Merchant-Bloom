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
const tutorialSeen = [];
async function login(email) {
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
  const page = await ctx.newPage();
  await page.goto(`${BASE}/login`);
  await page.fill("#email", email);
  await page.fill("#password", PASSWORD);
  await Promise.all([page.waitForURL(/\/dashboard/), page.click("button[type=submit]")]);
  // First sign-in shows the tutorial video; check it, then dismiss it (it stays dismissed for this user).
  const tutorial = page.locator("[data-tutorial-modal]");
  await tutorial.waitFor({ timeout: 5000 }).catch(() => {});
  if (await tutorial.count()) { tutorialSeen.push(email); await page.getByRole("button", { name: "Close tutorial" }).click(); }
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
  // The product walkthrough video is public (synthetic data only); nothing else is.
  await page.goto(`${BASE}/walkthrough`);
  check(page.url().endsWith("/walkthrough") && (await page.locator("video#walkthrough-video").count()) === 1, "Public walkthrough page loads without signing in");
  const wv = await page.request.get(`${BASE}/walkthrough/merchant-bloom-walkthrough.mp4`, { headers: { Range: "bytes=0-1023" } });
  check(wv.status() === 206, `Walkthrough video is served publicly (HTTP ${wv.status()})`);
  const tv = await page.request.get(`${BASE}/tutorial/team-tour.mp4`, { maxRedirects: 0 });
  check(tv.status() === 307, `In-app tutorial videos still need a sign-in (HTTP ${tv.status()})`);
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
await beta.page.getByText("Record not found").first().waitFor({ timeout: 10000 }).catch(() => {});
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
check(/Imported/.test(first) && /\b0 already imported/.test(first), "First import of the December file succeeds");
if (!/Imported/.test(first)) console.log(first);
await shot(staff.page, "05-import-first-time");
const second = await importFile("1_northline_residuals_2026-12.csv", "Northline Processing", "2026-12");
check(/Duplicate file/.test(second), "Importing the exact same file again is refused — nothing imported");
await shot(staff.page, "06-import-same-file-twice");
const third = await importFile("2_northline_residuals_2026-12_REEXPORT.csv", "Northline Processing", "2026-12");
check(/File layout changed — nothing was imported/.test(third),
  "A copy with different column names is held as a layout change — nothing is posted until the owner approves the mapping");
await shot(staff.page, "07-import-reexport-duplicates");
const fourth = await importFile("3_harbor_residuals_2026-12_with_errors.csv", "Harbor Pay", "2026-12");
check(/2 row\(s\) rejected/.test(fourth) && /1 held for review/.test(fourth), "Bad rows are rejected and the unknown MID is held for review, not created");
if (!/rejected/.test(fourth)) console.log(fourth);
await staff.page.click("text=Review import details");
await staff.page.waitForURL(/\/imports\//);
await shot(staff.page, "08-import-detail-row-notes", true);

// --- Multiple legitimate lines for one MID in one month -------------------------
// This file adds a "Line Type" column, so its layout differs: the owner approves
// the new mapping in the exception queue first, then the file posts.
const held = await importFile("4_northline_fees_2026-12_multi_line.csv", "Northline Processing", "2026-12");
check(/File layout changed/.test(held), "A file with a new column is held until the owner approves the layout");
const ownerEarly = await login("owner.demo@example.com");
await ownerEarly.page.goto(`${BASE}/exceptions`);
const layoutRow = ownerEarly.page.locator("tr", { hasText: "line type" }).first();
await layoutRow.getByPlaceholder("Why the new columns are right").fill("Processor added a Line Type column for fees (demo)");
await layoutRow.getByRole("button", { name: "Approve new layout" }).click();
await ownerEarly.page.waitForTimeout(1500);
await shot(ownerEarly.page, "08a-owner-approves-layout");
await ownerEarly.ctx.close();
const fifth = await importFile("4_northline_fees_2026-12_multi_line.csv", "Northline Processing", "2026-12");
check(/5 new line\(s\)/.test(fifth) && /3 already imported/.test(fifth),
  "Fee/adjustment lines for the same MID+month are added; the 3 base residual lines are caught as duplicates");
if (!/5 new line/.test(fifth)) console.log(fifth);
await shot(staff.page, "08b-import-multi-line-types");

// --- Staff exports are blocked (owner-only full exports) -------------------------
const staffExport = await staff.page.request.get(`${BASE}/api/export/residuals`);
check(staffExport.status() === 403, `Staff export of residuals is refused (HTTP ${staffExport.status()})`);
const staffExport2 = await staff.page.request.get(`${BASE}/api/export/merchants`);
check(staffExport2.status() === 403, `Staff export of merchants is refused (HTTP ${staffExport2.status()})`);

// --- Staff proposes a correction: nothing changes until the owner approves -------
const card = (page, title) => page.locator(`text=${title}`).first().locator("..");
await staff.page.goto(`${BASE}${alphaLineHref}`);
const originalText = await card(staff.page, "Original (as imported)").innerText();
const currentBefore = await card(staff.page, "Current amount").innerText();
const payoutBefore = await card(staff.page, "ISO payout").innerText();
await staff.page.fill("#corrected_amount", "123.45");
await staff.page.fill("#reason", "Processor credit memo CM-2291 (demo)");
await staff.page.click("button:has-text('Send for owner approval')");
await staff.page.waitForSelector("text=Waiting for owner approval");
await staff.page.reload();
check((await card(staff.page, "Current amount").innerText()) === currentBefore, "Staff proposal does NOT change the current amount");
check((await card(staff.page, "ISO payout").innerText()) === payoutBefore, "Staff proposal does NOT change the ISO payout");
check((await staff.page.getByText("Waiting for owner approval").count()) > 0, "Proposal shows as waiting for owner approval");
check(!(await staff.page.getByRole("button", { name: "Approve" }).count()), "Staff cannot approve their own proposal");
await shot(staff.page, "09a-staff-proposal-pending", true);

// ISO can't see an unapproved proposal
await alpha.page.goto(`${BASE}${alphaLineHref}`);
check(!(await alpha.page.getByText("CM-2291").count()), "Alpha does not see the unapproved proposal");

// --- Owner approves ---------------------------------------------------------------
const owner = await login("owner.demo@example.com");
await owner.page.goto(`${BASE}/approvals`);
check((await owner.page.getByText("CM-2291").count()) > 0, "Proposal is in the owner's Approvals queue");
await shot(owner.page, "09b-owner-approvals-queue", true);
await owner.page.goto(`${BASE}${alphaLineHref}`);
await owner.page.getByRole("button", { name: "Approve" }).click();
await owner.page.waitForSelector("text=/proposed by .* approved by/");
await owner.page.reload();
check((await card(owner.page, "Original (as imported)").innerText()) === originalText, "Original amount is unchanged after approval");
check((await card(owner.page, "Current amount").innerText()).includes("$123.45"), "Approved amount $123.45 is now current");
check((await owner.page.getByText(/proposed by .* approved by/).count()) > 0, "History shows who proposed and who approved");
await shot(owner.page, "09-correction-keeps-original", true);
const ownerExport = await owner.page.request.get(`${BASE}/api/export/residuals`);
check(ownerExport.ok() && (await ownerExport.text()).split("\n")[0].includes("Line Type"), "Owner can export the full residual file (with Line Type)");
await owner.page.goto(`${BASE}/audit`);
check((await owner.page.getByText("CM-2291").count()) > 0, "Proposal and approval appear in the audit log");
await shot(owner.page, "10-audit-log");
// --- Per-merchant split override: staff proposes, owner approves ------------------
await staff.page.goto(`${BASE}${alphaMerchantHref}`);
await staff.page.check("input[name=change_split]");
await staff.page.fill("input[name=split_pct_override]", "55");
await staff.page.fill("#mreason", "Signed split amendment 12/15 (demo)");
await staff.page.click("button:has-text('Send for owner approval')");
await staff.page.waitForSelector("text=ISO / split change waiting for approval");
check(!(await staff.page.getByRole("button", { name: "Approve" }).count()), "Staff split-override proposal waits for the owner");
await shot(staff.page, "09c-staff-split-proposal", true);
await owner.page.goto(`${BASE}/approvals`);
await owner.page.getByRole("button", { name: "Approve" }).first().click();
await owner.page.waitForSelector("text=No ISO or split changes waiting");
await owner.page.goto(`${BASE}${alphaMerchantHref}`);
check((await owner.page.getByText("55%").count()) > 0, "Owner approved the split override; merchant now shows 55%");
await shot(owner.page, "09d-owner-approved-split", true);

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
await owner.page.goto(`${BASE}/users`);
await shot(owner.page, "14-owner-users");
await owner.page.goto(`${BASE}/partners`);
await shot(owner.page, "15-owner-partners");

check(new Set(tutorialSeen).size === 4, `Tutorial popup shown on first sign-in (${new Set(tutorialSeen).size}/4 users)`);
{
  await owner.page.reload();
  check(!(await owner.page.locator("[data-tutorial-modal]").count()), "Tutorial does not reopen once dismissed");
  await owner.page.getByRole("button", { name: "Watch the tutorial" }).click();
  check((await owner.page.locator("[data-tutorial-modal] video source").getAttribute("src")) === "/tutorial/team-tour.mp4", "Owner can reopen the team tutorial from the sidebar");
  const vid = await owner.page.request.get(`${BASE}/tutorial/team-tour.mp4`, { headers: { Range: "bytes=0-1023" } });
  check(vid.ok(), `Tutorial video is served (HTTP ${vid.status()})`);
  await shot(owner.page, "16-tutorial-popup");
  await alpha.page.getByRole("button", { name: "Watch the tutorial" }).click();
  check((await alpha.page.locator("[data-tutorial-modal] video source").getAttribute("src")) === "/tutorial/partner-tour.mp4", "ISO partner gets the partner tutorial");
}

await browser.close();
console.log(failures ? `\n${failures} CHECK(S) FAILED` : "\nALL END-TO-END CHECKS PASSED");
process.exit(failures ? 1 : 0);
