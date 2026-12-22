/**
 * Two companies, two installations (X16). Nothing from one may open the other.
 *
 *   ONE_URL, ONE_ENV   address and .env file of the first installation
 *   TWO_URL, TWO_ENV   the same for the second
 *   node tests/e2e/companies.mjs
 *
 * Test installations only: it creates one owner and one merchant in each.
 */
import { readFileSync } from "node:fs";
import { chromium } from "playwright";
import { createClient } from "@supabase/supabase-js";

const read = (f) => Object.fromEntries(readFileSync(f, "utf8").split("\n").filter((l) => /^[A-Z_]+=/.test(l)).map((l) => [l.slice(0, l.indexOf("=")), l.slice(l.indexOf("=") + 1).replace(/^"|"$/g, "")]));
const site = (n) => { const env = read(process.env[`${n}_ENV`]); return { url: process.env[`${n}_URL`], env, api: env.NEXT_PUBLIC_SUPABASE_URL, anon: env.NEXT_PUBLIC_SUPABASE_ANON_KEY, admin: createClient(env.NEXT_PUBLIC_SUPABASE_URL, env.SUPABASE_SERVICE_ROLE_KEY, { auth: { persistSession: false } }) }; };
const one = site("ONE"), two = site("TWO"), PW = "Separate!2026-test", stamp = Date.now();
let failures = 0;
const check = (ok, msg, detail) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok || !detail ? "" : ` (${detail})`}`); if (!ok) failures++; };

for (const [s, name] of [[one, "one"], [two, "two"]]) {
  s.email = `owner-${name}-${stamp}@example.com`; s.shop = `Only ${name} ${stamp}`; s.mid = `9${name === "one" ? 1 : 2}${String(stamp).slice(-8)}`;
  const { data, error } = await s.admin.auth.admin.createUser({ email: s.email, password: PW, email_confirm: true, app_metadata: { role: "owner", full_name: `Owner ${name}` } });
  if (error) throw error;
  const { error: e2 } = await s.admin.from("merchants").insert({ mid: s.mid, dba_name: s.shop, processor: "Northline Processing", house_approved: true });
  if (e2) throw e2;
  const { error: e3 } = await s.admin.from("profiles").upsert({ id: data.user.id, email: s.email, full_name: `Owner ${name}`, role: "owner", active: true, must_change_password: false });
  if (e3) throw e3;
  s.user = data.user.id;
}
for (const k of ["VAULT_ENCRYPTION_KEY", "CRON_SECRET", "NEXT_PUBLIC_SUPABASE_URL"]) check(one.env[k] && one.env[k] !== two.env[k], `Separate ${k}`);

const browser = await chromium.launch();
for (const [here, there] of [[one, two], [two, one]]) {
  const from = here === one ? "Company 1" : "Company 2";
  const { data } = await createClient(here.api, here.anon, { auth: { persistSession: false } }).auth.signInWithPassword({ email: here.email, password: PW });
  const token = data.session.access_token, call = (path, init = {}) => fetch(`${there.api}${path}`, { ...init, headers: { apikey: there.anon, Authorization: `Bearer ${token}`, "content-type": "application/json", ...init.headers } });
  const rest = await call("/rest/v1/merchants?select=mid&limit=1"); check(rest.status === 401, `${from}: its session is refused by the other database`, rest.status);
  const rpc = await call("/rest/v1/rpc/data_manifest", { method: "POST", body: "{}" }); check(rpc.status === 401, `${from}: and by the other database's functions`, rpc.status);
  const ctx = await browser.newContext(), page = await ctx.newPage();
  await page.goto(`${there.url}/login`); await page.fill("#email", here.email); await page.fill("#password", PW); await page.click("button[type=submit]"); await page.getByText(/incorrect|invalid|wrong|not match/i).first().waitFor({ timeout: 10000 }).catch(() => {});
  check(new URL(page.url()).pathname === "/login", `${from}: its owner cannot sign in at the other site`, page.url());
  const { data: log } = await there.admin.from("audit_log").select("action, new_data, actor_email").order("id", { ascending: false }).limit(20);
  check((log ?? []).some((l) => JSON.stringify(l).includes(here.email)), `${from}: the refused sign-in is in the other site's log`);
  // Its own session, cookies included, carried over to the other site.
  await page.goto(`${here.url}/login`); await page.fill("#email", here.email); await page.fill("#password", PW); await page.click("button[type=submit]"); await page.waitForURL((u) => !u.pathname.startsWith("/login")); await page.waitForLoadState("networkidle");
  await page.goto(`${here.url}/search?q=${encodeURIComponent("Only ")}`); const mine = await page.locator("body").innerText();
  check(!mine.includes(there.shop), `${from}: search does not find the other company's merchant`);
  const cookies = await ctx.cookies(here.url), other = await browser.newContext(); await other.addCookies(cookies.map(({ name, value }) => ({ name, value, url: there.url })));
  const visit = await other.newPage(); await visit.goto(`${there.url}/merchants`); check(new URL(visit.url()).pathname === "/login", `${from}: its cookies open nothing at the other site`, visit.url());
  for (const path of ["/api/export/merchants", "/api/export/residuals", "/api/export/cpa"]) { const r = await other.request.get(`${there.url}${path}`, { maxRedirects: 0 }); check(r.status() !== 200, `${from}: ${path} refused at the other site`, r.status()); }
  const tick = await fetch(`${there.url}/api/cron/tick`, { method: "POST", headers: { Authorization: `Bearer ${here.env.CRON_SECRET}` } }); check(tick.status === 401, `${from}: its scheduler cannot start the other site's jobs`, tick.status);
  // Access ended while signed in: told so, with nothing shown and no endless redirect.
  const { data: ended } = await here.admin.from("profiles").update({ active: false }).eq("id", here.user).select("id"); if (ended?.length !== 1) throw new Error("Access was not ended"); await page.goto(`${here.url}/merchants`).catch(() => {});
  check(await page.getByText("This account has no access").isVisible().catch(() => false), `${from}: someone whose access ended is told so`, page.url());
  await ctx.close(); await other.close();
}
await browser.close();
console.log(failures ? `\n${failures} CHECK(S) FAILED` : "\nTHE TWO COMPANIES ARE SEPARATE"); process.exit(failures ? 1 : 0);
