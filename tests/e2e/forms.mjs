/**
 * How forms behave: nothing typed is lost on an error, saved values stay on screen, a double click makes one record,
 * a table row keeps its own message, and the tutorial keeps the keyboard. Changes demo data, so use a fresh local stack.
 *   BASE_URL=http://localhost:3000 node tests/e2e/forms.mjs   (fresh seed, demo users, seed-launch.sql, seed-v66.sql)
 */
import { chromium } from "playwright";

const BASE = process.env.BASE_URL || "http://localhost:3000";
const PASSWORD = process.env.DEMO_PASSWORD || "BloomDemo!2026";
if (!/^http:\/\/(127\.0\.0\.1|localhost)[:/]/.test(`${BASE}/`)) throw new Error("This test writes records. It runs only against a local stack.");

let failures = 0;
const check = (ok, msg) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}`); if (!ok) failures++; };
const browser = await chromium.launch();

async function login(who, tutorial = false) {
  const page = await (await browser.newContext({ viewport: { width: 1440, height: 900 } })).newPage();
  page.setDefaultTimeout(10_000);
  await page.goto(`${BASE}/login`);
  await page.fill("#email", `${who}.demo@example.com`);
  await page.fill("#password", PASSWORD);
  await Promise.all([page.waitForURL((u) => u.pathname !== "/login"), page.click("button[type=submit]")]);
  const close = page.getByRole("button", { name: "Close tutorial" });
  await close.waitFor({ timeout: 5000 }).catch(() => {});
  if (!tutorial && (await close.count())) await close.click();
  return page;
}
const form = (page, name) => page.locator("main form").filter({ has: page.getByRole("button", { name, exact: true, includeHidden: true }) });
const go = (page, path) => page.goto(`${BASE}${path}`, { waitUntil: "networkidle" });
const step = async (name, run) => { try { await run(); } catch (e) { check(false, `${name}: ${e.message.split("\n")[0]}`); } };

const staff = await login("staff"), owner = await login("owner");

await step("settings", async () => {
  await go(owner, "/settings");
  const f = form(owner, "Save").filter({ has: owner.locator("[name=case_owner]") }), who = f.locator("[name=case_owner]");
  const other = await who.evaluate((e) => [...e.options].find((o) => o.value && !o.selected).value);
  await who.selectOption(other);
  await f.getByRole("button", { name: "Save" }).click();
  await f.getByRole("status").waitFor();
  check((await who.inputValue()) === other, "a saved choice stays on the screen");
  await f.locator("[name=case_default_hours]").fill("36");
  await f.getByRole("button", { name: "Save" }).click();
  await owner.waitForTimeout(1500);
  await owner.reload({ waitUntil: "networkidle" });
  check((await who.inputValue()) === other, "a second save does not bring the old choice back");
});

await step("errors", async () => {
  await go(staff, "/equipment");
  const f = form(staff, "Add").first();
  await f.locator("[name=serial]").fill("demo-t-1001");
  await f.locator("[name=model]").fill("Typed model");
  await f.getByRole("button", { name: "Add" }).click();
  await staff.getByText("That serial number is already registered.").waitFor();
  check((await f.locator("[name=model]").inputValue()) === "Typed model", "an error keeps what was typed");

  await go(owner, "/agreements");
  const a = form(owner, "Add agreement");
  await a.locator("[name=party]").selectOption({ index: 1 });
  await a.locator("[name=title]").fill("Number test");
  await a.locator("[name=ends_on]").fill("2030-01-01");
  await a.locator("[name=etf_kind]").selectOption({ index: 1 });
  await a.locator("[name=etf_amount]").fill("5 pct");
  await a.getByRole("button", { name: "Add agreement" }).click();
  await owner.getByText('"5 pct" is not a number').waitFor();
  check((await a.locator("[name=title]").inputValue()) === "Number test", "a number that cannot be read is refused, not dropped");
});

await step("one record", async () => {
  await go(staff, "/tasks");
  const f = form(staff, "Add task"), title = `Double click ${Date.now()}`;
  await f.locator("[name=title]").fill(title);
  await f.locator("[name=recurrence]").selectOption("weekly");
  await f.getByRole("button", { name: "Add task" }).click();
  check(await staff.getByText("A repeating task needs a due date.").waitFor().then(() => true, () => false), "a repeating task needs a due date");
  await f.locator("[name=recurrence]").selectOption("none");
  await f.getByRole("button", { name: "Add task" }).dblclick();
  await staff.getByText("Task added.").waitFor();
  await staff.waitForTimeout(1000);
  check((await staff.locator("main table").getByText(title).count()) === 1, "a double click makes one record");
  check((await f.locator("[name=title]").inputValue()) === "", "an add form is empty again after it worked");
});

await step("rows", async () => {
  await go(owner, "/agreements");
  const rows = owner.locator("main table").first().locator("tbody tr"), ends = (row) => row.locator("td").last().locator("input[type=date]");
  const second = await rows.nth(1).locator("td").first().innerText();
  await ends(rows.nth(1)).fill("2031-02-03");
  await rows.nth(0).locator("select[name=status]").selectOption("ended");
  await rows.nth(0).locator("td").last().getByRole("button", { name: "Save" }).click();
  await owner.waitForTimeout(2000);
  const at = await rows.evaluateAll((all) => all.filter((r) => [...r.querySelectorAll("input[type=date]")].some((i) => i.value === "2031-02-03")).map((r) => r.cells[0].innerText));
  check(at.length === 1 && at[0] === second, "text typed in a row stays with that row when the list changes");
});

await step("tutorial", async () => {
  const page = await login("iso.alpha", true);
  await page.locator("[data-tutorial-modal]").waitFor();
  let outside = 0;
  for (let i = 0; i < 14; i++) { await page.keyboard.press("Tab"); if (await page.evaluate(() => document.activeElement !== document.body && !document.activeElement.closest("[data-tutorial-modal]"))) outside++; }
  check(outside === 0, "the keyboard stays inside the open tutorial");
});

await browser.close();
console.log(failures ? `${failures} FAILED` : "FORM TESTS PASSED");
process.exit(failures ? 1 : 0);
