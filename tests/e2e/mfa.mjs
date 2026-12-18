import { chromium } from "playwright";
import { createHmac } from "node:crypto";
/**
 * Two-factor for every role, end to end in a real browser (TOTP codes generated here).
 * Owner is blocked until enrolled → requires it for everyone → ISO is locked out until it
 * enrols, then sees its own merchants → next sign-in asks for a code.
 * Changes demo state (enrols factors, sets the policy): reset the demo afterwards.
 *   BASE_URL=http://localhost:3000 node tests/e2e/mfa.mjs
 */
const B = process.env.BASE_URL || "http://localhost:3000", PW = process.env.DEMO_PASSWORD || "BloomDemo!2026";
const b32 = (s) => { const a = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"; let bits = ""; for (const c of s.replace(/=+$/, "").toUpperCase()) bits += a.indexOf(c).toString(2).padStart(5, "0");
  return Buffer.from(bits.match(/.{8}/g).map((x) => parseInt(x, 2))); };
const totp = (secret, off = 0) => { const c = Buffer.alloc(8); c.writeBigUInt64BE(BigInt(Math.floor(Date.now() / 30000) + off));
  const h = createHmac("sha1", b32(secret)).update(c).digest(); const o = h[19] & 15;
  return String(((h.readUInt32BE(o) & 0x7fffffff) % 1e6)).padStart(6, "0"); };
let fails = 0; const check = (ok, m) => { console.log(ok ? "PASS" : "FAIL", m); if (!ok) fails++; };
const br = await chromium.launch();
async function login(email) {
  const ctx = await br.newContext(); const p = await ctx.newPage();
  await p.goto(B + "/login"); await p.fill("#email", email); await p.fill("#password", PW);
  await p.click("button[type=submit]"); await p.waitForLoadState("networkidle"); await p.waitForTimeout(800);
  const close = p.getByRole("button", { name: "Close tutorial" }); if (await close.count()) await close.click();
  return p;
}
async function enroll(p) {
  await p.goto(B + "/account"); await p.getByRole("button", { name: "Set up authenticator app" }).click();
  const secret = (await p.locator("code").first().innerText()).replace(/\s/g, "");
  await p.fill("#code", totp(secret)); await p.getByRole("button", { name: "Turn on two-factor" }).click();
  await p.waitForLoadState("networkidle"); await p.waitForTimeout(1000);
  return secret;
}
// 1. Owner can't require MFA for everyone before setting it up
const owner = await login("owner.demo@example.com");
await owner.goto(B + "/settings"); await owner.check("input[value=all]"); await owner.getByRole("button", { name: "Save" }).first().click(); await owner.waitForTimeout(1200);
check((await owner.getByText(/two-factor/i).filter({ hasText: /first|before/i }).count()) > 0, "Owner without 2FA is stopped from requiring it for everyone");
// 2. Owner enrols, then requires it for everyone
await enroll(owner);
await owner.goto(B + "/settings"); await owner.check("input[value=all]"); await owner.getByRole("button", { name: "Save" }).first().click(); await owner.waitForTimeout(1200);
await owner.reload(); check(await owner.locator("input[value=all]").isChecked(), "Owner (with 2FA) sets 'Required for everyone'");
// 3. ISO signs in: blocked until enrolled, then sees data
const iso = await login("iso.alpha.demo@example.com");
check(/\/account/.test(iso.url()), `ISO without 2FA is sent to set it up (${iso.url().replace(B, "")})`);
await iso.goto(B + "/merchants"); check(/\/account/.test(iso.url()), "ISO can't open Merchants before enrolling");
await enroll(iso);
await iso.goto(B + "/merchants"); await iso.waitForLoadState("networkidle");
const n = await iso.locator("tbody tr").count();
check(/\/merchants/.test(iso.url()) && n === 14, `After enrolling, ISO sees its 14 merchants (saw ${n})`);
// 4. ISO signs in again: asked for a code, then in
const iso2 = await login("iso.alpha.demo@example.com");
check(/\/account/.test(iso2.url()), "Next sign-in asks the ISO for a code");
await br.close();
console.log(fails ? `${fails} FAILED` : "MFA FLOW PASSED");
