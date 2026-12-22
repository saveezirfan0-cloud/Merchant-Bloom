/**
 * V5.3 smoke test: every new screen renders for the roles that should see it,
 * and is refused for the roles that should not. Screenshots go to docs/screenshots/v53/.
 *   BASE_URL=http://localhost:3000 node tests/e2e/v53.mjs   (fresh seed + demo users)
 */
import { chromium } from "playwright";
import { mkdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const BASE = process.env.BASE_URL || "http://localhost:3000";
const PASSWORD = process.env.DEMO_PASSWORD || "BloomDemo!2026";
const shots = join(root, "docs", "screenshots", "v53");
mkdirSync(shots, { recursive: true });

let failures = 0;
const check = (ok, msg) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}`); if (!ok) failures++; };
const browser = await chromium.launch();

async function login(email) {
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
  const page = await ctx.newPage();
  await page.goto(`${BASE}/login`);
  await page.fill("#email", email);
  await page.fill("#password", PASSWORD);
  await Promise.all([page.waitForURL(/\/(dashboard|referrals)/), page.click("button[type=submit]")]);
  const close = page.getByRole("button", { name: "Close tutorial" });
  await close.waitFor({ timeout: 4000 }).catch(() => {});
  if (await close.count()) await close.click();
  return { ctx, page };
}

async function opens(page, path, heading, shot) {
  const res = await page.goto(`${BASE}${path}`);
  await page.waitForLoadState("networkidle");
  const h1 = (await page.locator("h1").first().textContent().catch(() => "")) ?? "";
  const ok = res?.status() === 200 && new URL(page.url()).pathname === path && h1.includes(heading);
  if (shot) await page.screenshot({ path: join(shots, `${shot}.png`), fullPage: true });
  return ok || `status ${res?.status()} url ${page.url()} h1 "${h1}"`;
}

// --- Staff: every working screen opens -------------------------------------------
const staff = await login("staff.demo@example.com");
for (const [path, heading, shot] of [
  ["/leads", "Leads", "staff-leads"], ["/tasks", "Tasks", "staff-tasks"], ["/search", "Search", null],
  ["/exceptions", "Exception", "staff-exceptions"], ["/rules", "Split rules", "staff-split-rules"],
  ["/money", "Deposits", "staff-deposits-statements"], ["/payouts", "Payouts", "staff-payouts"],
  ["/pricing", "Pricing", "staff-pricing"], ["/processors", "Processors", null], ["/partners", "Partners", null],
]) {
  const r = await opens(staff.page, path, heading, shot);
  check(r === true, `Staff opens ${path}${r === true ? "" : ` (${r})`}`);
}
await staff.page.goto(`${BASE}/processors`);
check(!(await staff.page.getByText("Private Rail").count()), "Staff cannot see the owner-only processor");
await staff.page.goto(`${BASE}/restore`);
check(!staff.page.url().includes("/restore"), "Staff cannot open the restore check");
await staff.page.goto(`${BASE}/comments`);
check(!staff.page.url().includes("/comments"), "Staff cannot open My Comments");
await staff.page.goto(`${BASE}/pricing`);
check(!(await staff.page.getByText("Reference rate").count()), "Staff do not see the owner-only reference rate");
await staff.ctx.close();

// --- ISO: no money tools, no pipeline ---------------------------------------------
const iso = await login("iso.alpha.demo@example.com");
for (const path of ["/payouts", "/leads", "/exceptions", "/money", "/pricing", "/processors"]) {
  await iso.page.goto(`${BASE}${path}`);
  check(!iso.page.url().includes(path), `ISO partner is refused ${path}`);
}
const r = await opens(iso.page, "/search", "Search", null);
check(r === true, `ISO partner can search their own records${r === true ? "" : ` (${r})`}`);
await iso.ctx.close();

// --- Referral partner: only their own portal --------------------------------------
const ref = await login("referral.demo@example.com");
check(ref.page.url().includes("/referrals"), "Referral partner lands on their portal");
await ref.page.screenshot({ path: join(shots, "referral-portal.png"), fullPage: true });
for (const path of ["/dashboard", "/merchants", "/residuals", "/statements", "/leads"]) {
  await ref.page.goto(`${BASE}${path}`);
  check(ref.page.url().includes("/referrals"), `Referral partner is redirected from ${path}`);
}
await ref.ctx.close();

// --- Owner: pricing savings and the TIER example ----------------------------------
const owner = await login("owner.demo@example.com");
const p = await opens(owner.page, "/pricing", "Pricing", null);
check(p === true, "Owner opens /pricing");
await owner.page.getByRole("button", { name: "Calculate" }).first().click();
await owner.page.getByText(/Savings \$/).first().waitFor({ timeout: 10000 }).catch(() => {});
const calc = await owner.page.locator("main").innerText();
check(/Cost: \$2,700\.00/.test(calc) && /Savings \$180\.00/.test(calc), "2,400 units cost $2,700; owner sees $180 savings against the reference");
await owner.page.getByRole("button", { name: "Split" }).click();
await owner.page.getByText("900 →").waitFor({ timeout: 10000 }).catch(() => {});
const split = await owner.page.locator("main").innerText();
check(/900 → \$1,012\.50/.test(split) && /800 → \$900\.00/.test(split) && /700 → \$787\.50/.test(split), "Weighted split 900/800/700 of $2,700 adds back to the total");
await owner.page.screenshot({ path: join(shots, "owner-pricing.png"), fullPage: true });
for (const [path, heading, shot] of [["/payouts", "Payouts", "owner-payouts"], ["/money", "Deposits", "owner-deposits-statements"], ["/exceptions", "Exception", "owner-exceptions"]]) {
  const r2 = await opens(owner.page, path, heading, shot);
  check(r2 === true, `Owner opens ${path}${r2 === true ? "" : ` (${r2})`}`);
}
await owner.ctx.close();

await browser.close();
console.log(failures ? `\n${failures} CHECK(S) FAILED` : "\nALL V5.3 SMOKE CHECKS PASSED");
process.exit(failures ? 1 : 0);
