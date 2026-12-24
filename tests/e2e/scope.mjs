/**
 * The last acceptance items that need a browser, on synthetic data.
 *   BASE_URL=… DATABASE_URL=… node tests/e2e/scope.mjs   (seed, demo users, seed-launch.sql, seed-v66.sql)
 * For dictation, start the app with TRANSCRIBE_API_URL=http://127.0.0.1:4390 and any TRANSCRIBE_API_KEY and TRANSCRIBE_MODEL.
 */
import { chromium } from "playwright";
import { execFileSync } from "node:child_process";
import { createServer } from "node:http";

const BASE = process.env.BASE_URL || "http://localhost:3000", DB = process.env.DATABASE_URL || "postgresql://postgres:postgres@127.0.0.1:54322/postgres";
let failures = 0;
const check = (ok, msg, detail) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok || !detail ? "" : ` (${detail})`}`); if (!ok) failures++; return ok; };
const sql = (q) => execFileSync("psql", [DB, "-X", "-q", "-A", "-t", "-c", q], { encoding: "utf8" }).trim();
let heard = 0;
const ear = createServer((req, res) => { req.resume(); req.on("end", () => { heard++; res.setHeader("content-type", "application/json"); res.end(JSON.stringify({ text: "Call Meadow Coffee House about the printer tomorrow" })); }); }).listen(4390);
const browser = await chromium.launch({ args: ["--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream"] });

async function login(who, { size = { width: 1440, height: 900 }, init } = {}) {
  const ctx = await browser.newContext({ viewport: size, timezoneId: "America/New_York", permissions: ["microphone"] });
  await ctx.addInitScript(() => { try { for (const r of ["owner", "staff", "iso", "referral", "cpa", "merchant"]) localStorage.setItem(`mb-tutorial-${r}`, "1"); } catch {} });
  if (init) await ctx.addInitScript(init);
  const page = await ctx.newPage(); page.setDefaultTimeout(12000);
  page.on("pageerror", (e) => check(false, `Script error on ${page.url()}`, e.message));
  await page.goto(`${BASE}/login`); await page.fill("#email", `${who}.demo@example.com`); await page.fill("#password", process.env.DEMO_PASSWORD || "BloomDemo!2026");
  await Promise.all([page.waitForURL((u) => !u.pathname.startsWith("/login")), page.click("button[type=submit]")]);
  const close = page.getByRole("button", { name: "Close tutorial" }); await close.waitFor({ timeout: 2500 }).catch(() => {}); if (await close.count()) await close.click();
  return page;
}
const sees = (page, text, ms = 9000) => page.getByText(text).first().waitFor({ timeout: ms }).then(() => true, () => false);
const wait = async (fn, ms = 9000) => { const end = Date.now() + ms; while (Date.now() < end) { if (await fn()) return true; await new Promise((r) => setTimeout(r, 200)); } return false; };
const tag = Date.now().toString(36).toUpperCase(), staffId = sql("select id from profiles where email = 'staff.demo@example.com'");

// Merchant list: every filter alone and with paging, against the database [U60-02]
{
  sql(`insert into merchants (mid, dba_name, program_id, iso_partner_id, status, opened_on, assigned_to) select 'F${tag}' || n, 'Filter ${tag} ' || lpad(n::text, 3, '0'), (select g.id from programs g join processors p on p.id = g.processor_id where p.visibility = 'open' order by g.id limit 1), (select id from iso_partners where code = 'ALPHA'), 'active', date '2025-01-01' + n, '${staffId}' from generate_series(1, 120) n`);
  sql(`insert into merchants (mid, dba_name, program_id, status, restricted) select 'H${tag}', 'Filter ${tag} hidden', id, 'active', true from programs limit 1`);
  const page = await login("staff"), rows = () => page.locator("table tbody tr").count(), go = (q) => page.goto(`${BASE}/merchants?${new URLSearchParams(q)}`);
  const seen = new Set(); let sizes = [];
  for (const p of [1, 2, 3]) { await go({ q: `Filter ${tag}`, page: String(p) }); sizes.push(await rows()); for (const t of await page.locator("table tbody tr").allInnerTexts()) seen.add(t.match(/Filter \S+ \S+/)?.[0]); }
  check(sizes.join() === "50,50,20" && seen.size === 120, "Merchants: 120 results over three pages, none twice, the private one not counted", `${sizes} / ${seen.size}`);
  const program = sql(`select program_id from merchants where mid = 'F${tag}1'`), n = (w) => Number(sql(`select count(*) from merchants m join programs g on g.id = m.program_id join processors p on p.id = g.processor_id where not m.restricted and p.visibility = 'open' and m.merged_into is null and ${w}`));
  for (const [name, q, w] of [["program", { program }, `m.program_id = '${program}'`], ["person", { person: staffId }, `m.assigned_to = '${staffId}'`], ["dates", { from: "2025-02-01", to: "2025-02-10" }, "m.opened_on between '2025-02-01' and '2025-02-10'"], ["program, person and dates", { program, person: staffId, from: "2025-03-01" }, `m.program_id = '${program}' and m.assigned_to = '${staffId}' and m.opened_on >= '2025-03-01'`]]) {
    await go(q); let got = await rows(); for (let p = 2; got === 50 * (p - 1); p++) { await go({ ...q, page: String(p) }); const more = await rows(); if (!more || (more === 1 && !(await page.locator("table tbody tr td a").count()))) break; got += more; }
    check(got === n(w), `Merchants: filter by ${name}`, `${got} shown, ${n(w)} in the database`);
  }
  await go({ q: `Filter ${tag}`, sort: "newest" }); check((await page.locator("table tbody tr").first().innerText()).includes(`Filter ${tag} 120`), "Merchants: newest first");
  await go({ from: "not-a-date", sort: "nonsense" }); check((await page.locator("h1").count()) === 1 && !(await page.getByText(/Something went wrong/).count()), "Merchants: a broken address shows the list, not an error");
  const iso = await login("iso.alpha"); await iso.goto(`${BASE}/merchants?person=${staffId}&sort=due&q=${encodeURIComponent(`Filter ${tag}`)}`);
  check((await iso.locator("table tbody tr").count()) === 50 && !(await iso.locator('select[name="person"], select[name="program"]').count()) && !(await iso.getByText("Next action").count()), "Merchants: an ISO has no internal filters or columns");
  await iso.context().close(); await page.context().close();
}

// Replacing a number, and the late statement label [U60-04, U58-04]
{
  const page = await login("owner"), old = sql(`select id from merchants where mid = 'F${tag}7'`);
  await page.goto(`${BASE}/merchants/${old}`);
  const prog = `(select program_id from merchants where id = '${old}')`, was = sql(`select live_status, expected_every_days from connection_routes where program_id = ${prog}`).split("|");
  for (const [late, set] of [[true, "live_status = 'live', expected_every_days = 1"], [false, "live_status = 'live', expected_every_days = 60"]]) {
    if (late) sql(`update residual_imports set created_at = now() - interval '9 days' where processor_id = (select processor_id from programs where id = ${prog})`);
    sql(`update connection_routes set ${set} where program_id = ${prog}`); await page.reload(); await page.getByText("Replace the number", { exact: true }).waitFor();
    check((await page.getByText("Statement late").count() > 0) === late, `Account: ${late ? '"Statement late" shows when the feed is late' : "and goes when it is on time"}`);
  }
  sql(`update connection_routes set live_status = '${was[0]}', expected_every_days = ${was[1]} where program_id = ${prog}`); await page.reload();
  await page.getByText("Replace the number", { exact: true }).click(); const f = page.locator("form", { has: page.getByRole("button", { name: "Replace", exact: true }) });
  await f.locator('[name="mid"]').fill(`F${tag}8`); await f.locator('[name="reason"]').fill("Processor moved platforms"); await f.getByRole("button", { name: "Replace" }).click();
  check(await sees(page, "already exists"), "Replace: a number in use is refused");
  await f.locator('[name="mid"]').fill(`N${tag}`); await f.locator('[name="reason"]').fill("Processor moved platforms"); await f.getByRole("button", { name: "Replace" }).click();
  check(await page.getByRole("link", { name: `N${tag}`, exact: true }).waitFor().then(() => true, () => false), "Replace: the old account links to the new number");
  await page.getByRole("link", { name: `N${tag}`, exact: true }).click(); check(await sees(page, "Replaces"), "Replace: and the new one links back");
  await page.context().close();
  const before = sql(`select status, closed_on from merchants where id = '${old}'`); check(before.startsWith("closed|"), "Replace: the old number is closed", before);
}

// Paid to each partner by year [U60-25]
{
  const y = new Date().getUTCFullYear(), batch = sql("insert into payout_batches (period) values (date '2020-01-01') on conflict do nothing returning id") || sql("select id from payout_batches limit 1");
  const item = sql(`insert into payout_items (batch_id, payee_kind, payee_id, period, amount, status) select '${batch}', 'iso', id, date '2020-01-01', 12.34, 'released' from iso_partners where code = 'BETA' returning id`), name = sql("select name from iso_partners where code = 'BETA'");
  sql(`insert into payout_transfers (item_id, reference, amount, outcome, released_at, attempt) values (${item}, 'E-${tag}', 12.34, 'confirmed', now(), 90)`);
  const page = await login("cpa"); await page.goto(`${BASE}/cpa?from=${y}-01&to=${y}-12`);
  const row = page.locator("tr", { hasText: name }).filter({ hasText: String(y) }).first(); check(await row.waitFor().then(() => true, () => false) && (await row.innerText()).includes("12.34"), "Accountant: what each partner was paid, by year"); await page.context().close();
}

// Tree: zoom and move by hand [U62-18]
{
  const page = await login("owner", { size: { width: 390, height: 844 } }); await page.goto(`${BASE}/partners/tree`); await page.getByRole("button", { name: "Expand all" }).click();
  const pane = page.locator("div.overflow-auto.max-h-\\[70vh\\]"), width = () => pane.locator("a").first().evaluate((e) => e.getBoundingClientRect().width), a = await width();
  for (let i = 0; i < 9; i++) await page.getByRole("button", { name: "Zoom in" }).click();
  check(await page.getByText("150%").count() === 1 && (await width()) > a * 1.3, "Tree: zooms in, to 150% at most");
  const box = await pane.boundingBox(); await page.mouse.move(box.x + 50, box.y + 50); await page.mouse.wheel(120, 80);
  check(await wait(() => pane.evaluate((e) => e.scrollLeft > 0 || e.scrollTop > 0), 3000), "Tree: moves inside its frame"); check(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), "Tree: the page itself does not move sideways on a phone");
  for (let i = 0; i < 12; i++) await page.getByRole("button", { name: "Zoom out" }).click(); check(await page.getByText("50%", { exact: true }).count() === 1, "Tree: zooms out, to 50% at least"); await page.context().close();
}

// My day reads itself again [V21]; notices [V33]; dictation with an interruption [V32]
{
  const page = await login("staff", { init: () => {
    window.__notes = []; class N { static permission = "granted"; static requestPermission = async () => "granted"; constructor(t, o) { window.__notes.push(o.body); setTimeout(() => this.onshow?.(), 0); } } window.Notification = N;
    const get = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices); navigator.mediaDevices.getUserMedia = async (c) => (window.__mic = await get(c));
  } });
  await page.goto(`${BASE}/my-day`); await page.locator("h1").first().waitFor();
  sql(`insert into tasks (title, assigned_to, due_on, priority) values ('Refresh ${tag}', '${staffId}', current_date, 'high')`);
  check(!(await page.getByText(`Refresh ${tag}`).count()), "My day: not there before"); await page.evaluate(() => { document.activeElement?.blur?.(); document.dispatchEvent(new Event("visibilitychange")); });
  check(await sees(page, `Refresh ${tag}`), "My day: new work appears when the tab comes back, without reloading");
  sql(`insert into alerts (dedupe_key, kind, audience, title) values ('e2e:${tag}', 'issue', 'staff', 'Secret account name ${tag}')`);
  await page.reload(); const mine = sql(`select id from alerts where dedupe_key = 'e2e:${tag}'`);
  check(await wait(async () => (await page.evaluate(() => window.__notes.length)) > 0), "Notices: shown in the browser"); check(!(await page.evaluate(() => window.__notes.join())).includes("Secret account"), "Notices: the text on the screen names no account", mine);
  const record = page.getByRole("button", { name: "Record", exact: true });
  if (check(await record.count() === 1, "Dictation: offered when transcription is connected")) {
    const live = () => page.evaluate(() => window.__mic?.getTracks().some((t) => t.readyState === "live") ?? false), stop = page.getByRole("button", { name: "Stop", exact: true });
    await record.click(); await stop.waitFor(); await page.waitForTimeout(600); await page.evaluate(() => window.__mic.getTracks().forEach((t) => t.stop()));
    check(await sees(page, "recording was interrupted") && heard === 0, "Dictation: an interrupted recording is not sent, and the page says so", `sent ${heard}`);
    await record.click(); await stop.waitFor(); await page.waitForTimeout(600); await stop.click();
    check(await sees(page, "Check the proposed task") && heard === 1 && !(await live()), "Dictation: a finished one becomes a proposal, and the microphone is off");
    check(sql(`select count(*) from tasks where title ilike '%about the printer%'`) === "0", "Dictation: no task before it is confirmed");
    await record.click(); await stop.waitFor(); await page.locator('a[href="/tasks"]').first().click(); await page.waitForURL(/\/tasks/); check(await wait(async () => !(await live()), 4000) && heard === 1, "Dictation: leaving the page switches the microphone off and sends nothing");
  }
  await page.context().close();
}

// One sequence: relock a processor and end a partner's access while both are signed in on a phone [U58-20]
{
  const phone = { size: { width: 390, height: 844 } }, staff = await login("staff", phone), iso = await login("iso.alpha", phone), m = sql(`select id from merchants where mid = 'F${tag}9'`), proc = sql(`select g.processor_id from merchants m join programs g on g.id = m.program_id where m.id = '${m}'`);
  const has = async (page, path, text) => { await page.goto(BASE + path); return (await page.locator("body").innerText()).includes(text); }, name = `Filter ${tag} 009`, list = `/merchants?q=${encodeURIComponent(name)}`;
  check(await has(staff, `/merchants/${m}`, name) && await has(iso, list, name), "Lock: before it, staff and the ISO see the account");
  sql(`update processors set visibility = 'locked' where id = '${proc}'`);
  try {
    check(!(await has(staff, `/merchants/${m}`, name)) && !(await has(staff, list, `F${tag}9`)) && !(await has(staff, `/search?q=${encodeURIComponent(name)}`, `F${tag}9`)), "Lock: gone for staff at the address, in the list and in search, without a new sign-in");
    check(!(await has(iso, `/merchants/${m}`, `F${tag}9`)) && !(await has(iso, list, `F${tag}9`)), "Lock: gone for the ISO too");
    const csv = await iso.request.get(`${BASE}/api/export/merchants`); check(!(await csv.text()).includes(`F${tag}9`), "Lock: and from the ISO's download");
    sql("update profiles set active = false where email = 'iso.alpha.demo@example.com'");
    await iso.goto(`${BASE}/merchants`); check(!(await iso.locator("body").innerText()).includes("Filter "), "End access: the open session shows no accounts"); check((await iso.request.get(`${BASE}/api/export/merchants`, { maxRedirects: 0 })).status() !== 200, "End access: and downloads nothing");
    sql(`update processors set visibility = 'open' where id = '${proc}'`); check(await has(staff, `/merchants/${m}`, name), "Unlock: staff see it again"); await iso.goto(`${BASE}/merchants`); check(!(await iso.locator("body").innerText()).includes("Filter "), "Unlock: the ended partner stays out");
  } finally { sql(`update processors set visibility = 'open' where id = '${proc}'`); sql("update profiles set active = true where email = 'iso.alpha.demo@example.com'"); }
}
// Documents only for the people who may see them, and the first step of connecting a calendar
{
  const page = await login("owner"), one = sql("select id from ds_templates where active order by created_at limit 1"), shop = sql("select id from merchants where dba_name = 'Meadow Coffee House'"), two = sql("insert into ds_templates (name, version, kind, external_id, fields, active) select 'Bank letter ' || gen_random_uuid(), 1, kind, 'pretend-' || gen_random_uuid(), '[]', true from ds_templates where id = '" + one + "' returning id").split("\n")[0];
  await page.goto(`${BASE}/signing/docusign/new?link=merchant:${shop}&t=${one}&t=${two}`);
  const text = async () => page.locator("main").innerText();
  while (await page.getByRole("button", { name: "Remove", exact: true }).count()) await page.getByRole("button", { name: "Remove", exact: true }).first().click();
  for (const [i, [who, mail]] of [["First Signer", "first.signer@example.com"], ["Second Signer", "second.signer@example.com"]].entries()) {
    await page.getByRole("button", { name: "Add a person" }).click(); await page.getByLabel(/^Name/).nth(i).fill(who); await page.getByLabel(/^E-mail/).nth(i).fill(mail);
  }
  await page.getByLabel(/^Sees Bank letter/).nth(0).uncheck();
  await page.getByRole("button", { name: "Save and review" }).click(); await page.waitForURL(/docusign\/[0-9a-f-]{36}$/);
  const id = page.url().split("/").pop();
  check(await sees(page, "2 envelopes") && sql(`select count(*) from ds_parts where envelope_id = '${id}'`) === "2", "Signing: two people who may see different documents make two envelopes, and the page says so");
  check(sql(`select count(*) from ds_part_people x join ds_parts p on p.id = x.part_id join ds_documents d on d.envelope_id = p.envelope_id and d.position = any (p.documents) join ds_recipients r on r.envelope_id = p.envelope_id and r.position = x.position where p.envelope_id = '${id}' and d.template_id = '${two}' and r.name = 'First Signer'`) === "0", "Signing: the first person is in no envelope with the bank letter", await text());
  let asked = ""; await page.route("https://accounts.google.com/**", (r) => { asked = r.request().url(); return r.fulfill({ body: "pretend Google" }); });
  await page.goto(`${BASE}/my-day`);
  if (await page.getByRole("button", { name: "Connect Google" }).count()) {
    await page.getByRole("button", { name: "Connect Google" }).click(); await wait(() => asked);
    const q = asked ? new URL(asked).searchParams : new URLSearchParams();
    check(q.get("scope")?.includes("calendar.app.created") && q.get("code_challenge_method") === "S256" && q.get("redirect_uri")?.endsWith("/api/calendar-sync/callback") && !!q.get("state"), "Calendar: Google is asked only for the CRM's own calendar", asked);
    await page.goto(`${BASE}/api/calendar-sync/callback?code=x&state=${"0".repeat(64)}`);
    check(page.url().includes("/my-day") && sql("select count(*) from calendar_connections") === "0", "Calendar: an answer nobody asked for connects nothing", page.url());
  } else console.log("SKIP  Calendar: start the app with GOOGLE_CALENDAR_CLIENT_ID and GOOGLE_CALENDAR_CLIENT_SECRET");
  await page.context().close();
}
await browser.close(); ear.close();
console.log(failures ? `${failures} failed` : "All remaining scope checks passed"); process.exit(failures ? 1 : 0);
