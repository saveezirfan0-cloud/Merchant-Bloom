/**
 * Narrated ~6 minute product walkthrough (new merchant -> active, approvals, reporting,
 * permissions, automation, scope). Records one segment per signed-in user plus title cards,
 * then joins them and writes captions, chapter timestamps and the narration script.
 *
 *   BASE_URL=http://localhost:3000 SUPABASE_URL=http://127.0.0.1:54321 SUPABASE_ANON_KEY=... \
 *   PIPER_BIN=/path/to/piper PIPER_VOICE=/path/to/en_US-lessac-high.onnx [OUT_DIR=walkthrough-out] \
 *   node scripts/tutorial/record-walkthrough.mjs
 *
 * Needs playwright, ffmpeg/ffprobe and piper (see record-tutorial.mjs). It creates a merchant,
 * proposals, approvals and imports, so run it on a freshly reset LOCAL database, never production.
 */
import { chromium } from "playwright";
import { createClient } from "@supabase/supabase-js";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { AUDIO_OUT, PIPER_ARGS, VOICE_FX } from "./voice.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const BASE = process.env.BASE_URL || "http://localhost:3000";
const PASSWORD = "BloomDemo!2026";
const { SUPABASE_URL, SUPABASE_ANON_KEY, PIPER_BIN, PIPER_VOICE } = process.env;
if (!SUPABASE_URL || !SUPABASE_ANON_KEY || !PIPER_BIN || !PIPER_VOICE) { console.error("Set SUPABASE_URL, SUPABASE_ANON_KEY, PIPER_BIN and PIPER_VOICE."); process.exit(1); }
const OUT_DIR = process.env.OUT_DIR || join(root, "walkthrough-out");
const ONLY = process.env.ONLY; // debug: record a single segment by index
mkdirSync(OUT_DIR, { recursive: true });
const work = mkdtempSync(join(tmpdir(), "mb-walk-"));
const W = 1440, H = 900;
// December file = the Northline sample plus the new merchant's first month (synthetic).
const CSV_FILE = join(work, "northline_residuals_2026-12.csv");
writeFileSync(CSV_FILE, readFileSync(join(root, "samples", "1_northline_residuals_2026-12.csv"), "utf8").trimEnd() + "\n841000099001,Lakeside Bakery,98250.40,2104,214.80\n");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
function run(cmd, args, input) {
  const r = spawnSync(cmd, args, { input, encoding: input ? "utf8" : undefined, maxBuffer: 1 << 26 });
  if (r.status !== 0) throw new Error(`${cmd} failed: ${r.stderr?.toString().slice(-1500)}`);
  return r.stdout?.toString() ?? "";
}
const duration = (f) => Number(run("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", f]).trim());
async function api(email) {
  const sb = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, { auth: { persistSession: false } });
  const { error } = await sb.auth.signInWithPassword({ email, password: PASSWORD });
  if (error) throw error;
  return sb;
}

const CURSOR_JS = `
  addEventListener("DOMContentLoaded", () => {
    const c = document.createElement("div");
    c.style.cssText = "position:fixed;z-index:2147483647;left:0;top:0;width:22px;height:22px;margin:-11px 0 0 -11px;border-radius:50%;background:rgba(16,185,129,.35);border:2px solid rgba(5,150,105,.95);box-shadow:0 2px 8px rgba(0,0,0,.25);pointer-events:none;transition:transform .12s;";
    const pos = JSON.parse(sessionStorage.getItem("__cur") || "[720,450]");
    c.style.left = pos[0] + "px"; c.style.top = pos[1] + "px";
    document.body.appendChild(c);
    addEventListener("mousemove", (e) => { c.style.left = e.clientX + "px"; c.style.top = e.clientY + "px"; sessionStorage.setItem("__cur", JSON.stringify([e.clientX, e.clientY])); }, true);
    addEventListener("mousedown", () => { c.style.transform = "scale(.7)"; }, true);
    addEventListener("mouseup", () => { c.style.transform = "scale(1)"; }, true);
  });`;

// Title card + "who is signed in" banner.
const cardHtml = (title, lines, kicker = "") => `<!doctype html><html><body style="margin:0;height:100vh;display:flex;align-items:center;justify-content:center;
  background:linear-gradient(135deg,#064e3b,#065f46 55%,#0f766e);font-family:Inter,system-ui,Segoe UI,Arial,sans-serif;color:#ecfdf5">
  <div style="max-width:1040px;padding:0 60px">
    ${kicker ? `<div style="font-size:22px;letter-spacing:.14em;text-transform:uppercase;color:#6ee7b7;margin-bottom:18px">${kicker}</div>` : ""}
    <div style="font-size:58px;font-weight:700;line-height:1.1;margin-bottom:34px">${title}</div>
    ${lines.map((l) => `<div style="font-size:27px;line-height:1.5;color:#d1fae5;margin:8px 0">${l}</div>`).join("")}
  </div></body></html>`;
const BANNER_JS = (who) => `addEventListener("DOMContentLoaded",()=>{const b=document.createElement("div");b.textContent=${JSON.stringify(who)};
  b.style.cssText="position:fixed;right:18px;bottom:18px;z-index:2147483646;background:rgba(6,78,59,.92);color:#ecfdf5;font:600 15px system-ui;padding:8px 14px;border-radius:999px;box-shadow:0 2px 10px rgba(0,0,0,.2);pointer-events:none";
  document.body.appendChild(b);});`;

async function recordSegment(idx, seg, browser) {
  for (const [i, s] of seg.scenes.entries()) {
    s.wav = join(work, `s${idx}-${i}.wav`);
    run(PIPER_BIN, ["-m", PIPER_VOICE, "-f", s.wav, ...PIPER_ARGS], s.say);
    s.dur = duration(s.wav);
  }
  let state;
  if (seg.email) {
    const pre = await browser.newContext({ viewport: { width: W, height: H } });
    const p0 = await pre.newPage();
    await p0.goto(`${BASE}/login`);
    await p0.fill("#email", seg.email); await p0.fill("#password", PASSWORD);
    await Promise.all([p0.waitForURL(/\/dashboard/), p0.click("button[type=submit]")]);
    const close = p0.getByRole("button", { name: "Close tutorial" });
    await close.waitFor({ timeout: 5000 }).catch(() => {});
    if (await close.count()) await close.click();
    state = await pre.storageState();
    await pre.close();
  }
  const ctx = await browser.newContext({ viewport: { width: W, height: H }, storageState: state, recordVideo: { dir: work, size: { width: W, height: H } } });
  await ctx.addInitScript(CURSOR_JS);
  if (seg.who) await ctx.addInitScript(BANNER_JS(seg.who));
  const page = await ctx.newPage();
  const t0 = Date.now();
  if (seg.email) { await page.goto(`${BASE}${seg.start || "/dashboard"}`); await page.waitForLoadState("networkidle"); }
  else await page.setContent(cardHtml(...seg.scenes[0].card));
  await page.mouse.move(W / 2, H / 2);
  await sleep(500);
  const start = (Date.now() - t0) / 1000;
  const h = {
    page,
    async go(path) { await page.goto(`${BASE}${path}`); await page.waitForLoadState("networkidle"); },
    async point(loc) { const box = await loc.first().boundingBox().catch(() => null); if (!box) return;
      await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2, { steps: 26 }); await sleep(250); },
    async click(loc) { await h.point(loc); await loc.first().click(); await page.waitForLoadState("networkidle"); },
    async type(loc, text) { await h.click(loc); await loc.first().pressSequentially(text, { delay: 55 }); },
    async scroll(dy) { for (let i = 0; i < 12; i++) { await page.mouse.wheel(0, dy / 12); await sleep(40); } },
    async card(...a) { await page.setContent(cardHtml(...a)); },
  };
  const cues = [];
  for (const s of seg.scenes) {
    const at = (Date.now() - t0) / 1000 - start;
    s.at = at;
    if (s.card && s !== seg.scenes[0]) await h.card(...s.card);
    if (s.act) await s.act(h);
    const until = t0 + (start + at + s.dur + 0.6) * 1000;
    while (Date.now() < until) await sleep(50);
    cues.push({ at, dur: s.dur, text: s.say, chapter: s.chapter });
  }
  await sleep(500);
  const total = (Date.now() - t0) / 1000 - start;
  const video = page.video();
  await page.close(); await ctx.close();
  const webm = await video.path();
  const mix = join(work, `s${idx}-mix.wav`);
  const args = ["-y"];
  seg.scenes.forEach((s) => args.push("-i", s.wav));
  const chains = seg.scenes.map((s, i) => `[${i}]adelay=${Math.round(s.at * 1000)}:all=1[a${i}]`).join(";");
  args.push("-filter_complex", `${chains};${seg.scenes.map((_, i) => `[a${i}]`).join("")}amix=inputs=${seg.scenes.length}:normalize=0,apad[out]`,
    "-map", "[out]", "-t", total.toFixed(2), "-ar", "48000", "-ac", "1", "-c:a", "pcm_s16le", mix);
  run("ffmpeg", args);
  // Video only here; the audio stays lossless WAV until the single final encode.
  const mp4 = join(work, `seg-${String(idx).padStart(2, "0")}.mp4`);
  run("ffmpeg", ["-y", "-ss", start.toFixed(2), "-i", webm, "-t", total.toFixed(2), "-an",
    "-c:v", "libx264", "-preset", "medium", "-crf", "22", "-pix_fmt", "yuv420p", "-r", "25", mp4]);
  // Trim/pad the narration to the encoded video length so segments never drift.
  const wav = join(work, `seg-${String(idx).padStart(2, "0")}.wav`);
  run("ffmpeg", ["-y", "-i", mix, "-af", "apad", "-t", duration(mp4).toFixed(3), "-ar", "48000", "-ac", "1", "-c:a", "pcm_s16le", wav]);
  console.log(`segment ${idx}: ${total.toFixed(1)}s`);
  return { mp4, wav, total: duration(mp4), cues };
}

// ------------------------------------------------------------------ the story ---
const NEW_MID = "841000099001";
const state = {};
async function prepare() {
  const owner = await api("owner.demo@example.com");
  const { data: beta } = await owner.from("merchants").select("id").eq("iso_partner_id", "65a1a622-8d07-4bf3-ad6e-829ec0380abf").limit(1).single();
  state.betaMerchant = beta.id;
  const { data: l1 } = await owner.from("residuals_view").select("id").eq("mid", "841000016632").eq("period", "2026-11-01").eq("line_type", "residual").single();
  const { data: l2 } = await owner.from("residuals_view").select("id").eq("mid", "841000000636").eq("period", "2026-11-01").eq("line_type", "residual").single();
  state.line1 = l1.id; state.line2 = l2.id;
  // The second proposal (the one the owner rejects) is sent off camera to keep the video short.
  const staff = await api("staff.demo@example.com");
  const { error } = await staff.rpc("request_correction", { p_line_id: l2.id, p_amount: 488.0, p_reason: "Merchant says November was underpaid. No credit memo yet." });
  if (error) throw error;
}

const row = (page, text) => page.locator("tr", { hasText: text });

const segments = [
  { scenes: [
    { chapter: "Introduction", card: ["Merchant Bloom", ["Partner &amp; residual CRM for a merchant-services ISO", "Recorded walkthrough · built by Saveez (Skofi)", "<span style='color:#a7f3d0'>All records are synthetic test data · narration is text-to-speech</span>"], "Walkthrough"],
      say: "This is a recorded walkthrough of Merchant Bloom, a partner and residual C R M for a merchant services ISO. Saveez at Skofi designed and built it as a working demo for this project. Every record you will see is synthetic test data, and the narration is text to speech. Everything on screen is working software, not a mockup. The end of the video lists what is not built yet." },
    { card: ["What this video covers", ["1 · Dashboard and navigation", "2 · A new merchant, from sign up to an active, earning account", "3 · Staff tasks: proposals, owner approval and rejection", "4 · Reporting, permissions, automation and integrations", "5 · What is built, and what is not"], "Contents"],
      say: "We will follow one new merchant from sign up to an active, earning account. Along the way you will see the dashboard, staff tasks and follow up, owner approvals and rejections, then reporting, permissions, automation and integrations." },
  ] },
  { email: "owner.demo@example.com", who: "Signed in as: Owner", scenes: [
    { chapter: "Dashboard and navigation", say: "We start signed in as the owner. The dashboard shows the latest month: total residuals, the house share, what the ISO partners earn, and a twelve month trend.",
      act: async (h) => { await h.point(h.page.getByText(/Residuals by month/)); await h.scroll(500); await sleep(1500); await h.scroll(-500); } },
    { say: "The sidebar holds every part of the system. Merchants, residuals, imports and statements for the day to day work. Approvals, partners, users, the audit log and settings for the owner. The badge on Approvals counts what is waiting for a decision.",
      act: async (h) => { for (const n of ["Merchants", "Residuals", "Imports", "Statements", "Approvals", "Partners", "Users", "Audit log", "Settings"]) { await h.point(h.page.getByRole("link", { name: n })); await sleep(350); } } },
    { say: "Partners holds each ISO and its default revenue split. Alpha Payments Group earns forty percent by default, and an individual merchant can have its own split.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Partners" })); await sleep(600); await h.point(h.page.getByText(/Alpha Payments Group/).first()); } },
  ] },
  { email: "staff.demo@example.com", who: "Signed in as: Staff", start: "/merchants", scenes: [
    { chapter: "New merchant: sign up to active", say: "Now we switch to a staff member. A bakery has just signed through ISO Alpha. Staff open Merchants, then New merchant.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "New merchant" })); } },
    { say: "They enter the MID, the business name, the processor and the partner, with the status set to Pending while the account is being boarded.",
      act: async (h) => {
        await h.type(h.page.locator("#mid"), NEW_MID); await h.type(h.page.locator("#dba_name"), "Lakeside Bakery");
        await h.type(h.page.locator("#processor"), "Northline Processing");
        await h.point(h.page.locator("#status")); await h.page.selectOption("#status", "pending");
        await h.point(h.page.locator("#iso_partner_id")); await h.page.selectOption("#iso_partner_id", { label: "Alpha Payments Group (demo) (40% default)" });
        await h.type(h.page.locator("#contact_name"), "Dana Sample");
      } },
    { say: "Internal notes hold the follow up, here a reminder to confirm the terminal delivery. These notes are only ever visible to staff, never to the partner.",
      act: async (h) => { await h.type(h.page.locator("#notes"), "Follow up Friday: confirm terminal delivered and first batch settled."); await h.click(h.page.getByRole("button", { name: "Create merchant" })); await h.page.waitForURL(/\/merchants\/[0-9a-f-]{36}$/); await sleep(800); } },
    { say: "The partner agreement gives this merchant fifty percent instead of forty. Staff cannot change money settings directly. They propose the new split with a reason, and it goes to the owner.",
      act: async (h) => {
        await h.scroll(450);
        await h.click(h.page.locator("input[name=change_split]")); await h.type(h.page.locator("input[name=split_pct_override]"), "50");
        await h.type(h.page.locator("#mreason"), "Signed split amendment, 50% for this merchant");
        await h.click(h.page.getByRole("button", { name: "Send for owner approval" }));
        await h.page.waitForSelector("text=ISO / split change waiting for approval"); await h.point(h.page.getByText("ISO / split change waiting for approval"));
      } },
    { chapter: "Staff tasks: corrections", say: "Corrections to money work the same way. A processor credit memo changes last month's residual for Aspen Hardware. Staff enter the corrected amount and the reason.",
      act: async (h) => { await h.go(`/residuals/${state.line1}`); await sleep(500); await h.scroll(350);
        await h.type(h.page.locator("#corrected_amount"), "512.40"); await h.type(h.page.locator("#reason"), "Processor credit memo CM-2291: chargeback reversal"); } },
    { say: "Once it is sent, it waits for the owner. The original imported amount is locked, and nothing changes for the partner until the owner decides.",
      act: async (h) => { await h.click(h.page.getByRole("button", { name: "Send for owner approval" })); await h.page.waitForSelector("text=Waiting for owner approval"); await h.point(h.page.getByText("Waiting for owner approval")); await sleep(800); await h.scroll(-400); await h.point(h.page.getByText("Original (as imported)")); } },
  ] },
  { email: "owner.demo@example.com", who: "Signed in as: Owner", start: "/approvals", scenes: [
    { chapter: "Owner approval and rejection", say: "Back as the owner, everything waiting is in Approvals. Each item shows the current value, the proposed value, who asked, and why. There are two corrections and the new merchant's split.",
      act: async (h) => { await sleep(600); await h.point(row(h.page, "CM-2291")); await sleep(900); await h.point(row(h.page, "No credit memo yet")); await sleep(900); await h.point(row(h.page, "Lakeside")); } },
    { say: "The credit memo correction is backed by a document, so the owner approves it.",
      act: async (h) => { await h.click(row(h.page, "CM-2291").getByRole("button", { name: "Approve" })); await sleep(800); } },
    { say: "The second correction has no credit memo behind it, so the owner rejects it. Rejecting always needs a reason, and the staff member will see it.",
      act: async (h) => { const r = row(h.page, "No credit memo yet"); await h.click(r.getByRole("button", { name: "Reject…" }));
        await h.type(h.page.locator("input[name=note]").first(), "No credit memo on file. Ask the processor for one, then resubmit.");
        await h.click(h.page.getByRole("button", { name: "Reject", exact: true })); await sleep(800); } },
    { say: "Then the owner approves the fifty percent split for the new bakery. The queue is now clear.",
      act: async (h) => { await h.click(row(h.page, "Lakeside").getByRole("button", { name: "Approve" })); await sleep(900); await h.scroll(300); } },
    { chapter: "Import and activation", say: "At month end the processor sends its residual file. Under Imports, the owner or staff upload the C S V, pick the processor and the month, and import.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Imports" }));
        await h.point(h.page.locator("#file")); await h.page.setInputFiles("#file", CSV_FILE);
        await h.type(h.page.locator("#processor"), "Northline Processing"); await h.point(h.page.locator("#period")); await h.page.fill("#period", "2026-12");
        await h.click(h.page.locator("button:has-text('Import file')")); await h.page.waitForSelector("[data-import-result=done]", { timeout: 30000 }); } },
    { say: "Every row is matched to a merchant by MID, including the new bakery. Amounts with dollar signs or brackets are understood, any unknown MID is created as an unassigned merchant for staff to assign, and each partner's payout is calculated automatically.",
      act: async (h) => { await h.point(h.page.locator("[data-import-result=done]")); } },
    { say: "If someone imports the same month again, even from a re-exported copy with different columns, every row is caught as a duplicate. Nothing is ever counted twice.",
      act: async (h) => { await h.page.setInputFiles("#file", join(root, "samples", "2_northline_residuals_2026-12_REEXPORT.csv"));
        await h.page.fill("#processor", "Northline Processing"); await h.page.fill("#period", "2026-12");
        await h.click(h.page.locator("button:has-text('Import file')")); await h.page.waitForSelector("text=/0 of \\d+ row/", { timeout: 30000 }); await h.point(h.page.getByText(/0 of \d+ row/)); } },
    { say: "Here is the bakery now. It has its first residual month, paid at the approved fifty percent split. The owner sets the status to Active, and it is now a live, earning account.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Merchants" })); await h.type(h.page.locator("input[name=q]"), "Lakeside"); await h.page.keyboard.press("Enter"); await h.page.waitForLoadState("networkidle");
        await h.click(h.page.locator("tbody tr a", { hasText: "Lakeside Bakery" })); await sleep(600); await h.point(h.page.getByText("50%").first()); await sleep(600);
        await h.click(h.page.getByRole("link", { name: "Edit merchant" })); await h.point(h.page.locator("#status")); await h.page.selectOption("#status", "active");
        await h.click(h.page.getByRole("button", { name: "Save changes" })); await h.page.waitForURL(/\/merchants\/[0-9a-f-]{36}$/); await sleep(400); await h.point(h.page.getByText(/^Active$/i).first()); } },
    { chapter: "Reporting", say: "For reporting, Residuals lists every line and can be filtered by month, partner, merchant, or only corrected lines.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Residuals" })); await h.point(h.page.locator("[name=period]")); await h.point(h.page.locator("[name=iso]")); await h.point(h.page.locator("[name=corrected]")); await h.scroll(400); } },
    { say: "Statements builds each partner's monthly statement, ready to print, save as a P D F, or download as a spreadsheet. Full exports of all merchants and residuals are for the owner only.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Statements" })); await sleep(700); await h.scroll(350); await sleep(800); await h.scroll(-350); await h.point(h.page.getByRole("link", { name: /CSV/ })); } },
    { chapter: "Audit trail and permissions", say: "The audit log is written by the database itself, so nothing can skip it. It shows the new merchant, both proposals, the approval, the rejection with its reason, the imports, sign ins and downloads.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Audit log" })); await sleep(700); await h.scroll(400); } },
    { say: "Users controls who can sign in and their role: owner, staff, or ISO partner. In Settings, the owner can require two factor sign in for everyone, with an authenticator app.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Users" })); await sleep(1500); await h.click(h.page.getByRole("link", { name: "Settings" })); await h.point(h.page.getByText("Required for everyone")); } },
  ] },
  { email: "staff.demo@example.com", who: "Signed in as: Staff", start: `/approvals`, scenes: [
    { chapter: "Staff follow-up", say: "Staff see each outcome. The rejected correction shows the owner's reason, so the follow up is clear: get the credit memo, then resubmit.",
      act: async (h) => { await h.go(`/residuals/${state.line2}`); await sleep(500); await h.point(h.page.getByText(/No credit memo on file/).first()); } },
  ] },
  { email: "iso.alpha.demo@example.com", who: "Signed in as: ISO partner (Alpha)", start: "/merchants", scenes: [
    { chapter: "Partner view", say: "Finally, the partner's view, signed in as ISO Alpha. Partners only see their own merchants, now including the new bakery, and their own payouts. The whole portal is read only.",
      act: async (h) => { await h.scroll(300); await sleep(500); await h.scroll(-300); await h.point(h.page.locator("input[name=q]")); } },
    { say: "The approved correction appears on their line with its reason. The rejected proposal never reached them.",
      act: async (h) => { await h.go(`/residuals/${state.line1}`); await h.point(h.page.getByText(/CM-2291/).first()); } },
    { say: "If a partner opens a direct link to another partner's merchant, they get Record not found. This is enforced inside the database with row level security, not just hidden on the screen.",
      act: async (h) => { await h.go(`/merchants/${state.betaMerchant}`); await h.point(h.page.getByText("Record not found")); } },
  ] },
  { scenes: [
    { chapter: "Automation and integrations", card: ["Automation &amp; integrations", ["Automatic: duplicate protection, payout splits, unknown-MID handling,", "approval routing, database-level audit trail, MFA enforcement", "Integrations today: processor CSV in · CSV / PDF statements out", "Supabase (database, sign-in, daily backups) · Vercel (hosting)"], "In short"],
      say: "To sum up the automation: duplicate protection on every import, automatic payout splits, unknown merchants flagged for assignment, approval routing, and an audit trail written by the database. Integrations today are file based: processor C S V files in, C S V and P D F statements out. Supabase provides the database, sign in and daily backups, and Vercel hosts the app." },
    { chapter: "Built vs not built", card: ["What is built, and what is not", ["Built and working: everything shown in this video", "Not built yet: sales lead pipeline before sign-up,", "task reminders and email notifications, live processor API feeds,", "accounting and e-signature integrations: quoted separately"], "Scope"],
      say: "To be clear about scope: nothing in this video is a mockup. What is not built yet is a sales lead pipeline before a merchant signs, task reminders and email notifications, live processor A P I feeds, and accounting or e signature integrations. Those can be quoted separately." },
    { card: ["Thank you", ["Built by Saveez (Skofi): database design, security rules,", "approval workflow, import engine, every screen,", "automated tests, and this walkthrough", "<span style='color:#a7f3d0'>Synthetic data only</span>"], "Merchant Bloom"],
      say: "Saveez built the database design, the security rules, the approval workflow, the import engine, every screen, the automated tests and this walkthrough. Thank you for watching." },
  ] },
];

await prepare();
const browser = await chromium.launch();
const parts = [];
for (const [i, seg] of segments.entries()) {
  if (ONLY !== undefined && String(i) !== ONLY) continue;
  parts.push(await recordSegment(i, seg, browser));
}
await browser.close();

// Join segments; captions and chapter list with offsets.
const list = join(work, "list.txt");
writeFileSync(list, parts.map((p) => `file '${p.mp4}'`).join("\n"));
const joined = join(work, "joined.mp4");
run("ffmpeg", ["-y", "-f", "concat", "-safe", "0", "-i", list, "-c", "copy", joined]);
const wlist = join(work, "wavs.txt");
writeFileSync(wlist, parts.map((p) => `file '${p.wav}'`).join("\n"));
const voice = join(work, "voice.wav");
run("ffmpeg", ["-y", "-f", "concat", "-safe", "0", "-i", wlist, "-c", "copy", voice]);
const final = join(OUT_DIR, "merchant-bloom-walkthrough.mp4");
run("ffmpeg", ["-y", "-i", joined, "-i", voice, "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-af", VOICE_FX,
  ...AUDIO_OUT, "-shortest", "-movflags", "+faststart", final]);
run("ffmpeg", ["-y", "-ss", "2", "-i", final, "-frames:v", "1", "-q:v", "3", join(OUT_DIR, "merchant-bloom-walkthrough.jpg")]);
const ts = (t) => { const ms = Math.max(0, Math.round(t * 1000)); const p = (n, l = 2) => String(n).padStart(l, "0");
  return `${p(Math.floor(ms / 3600000))}:${p(Math.floor(ms / 60000) % 60)}:${p(Math.floor(ms / 1000) % 60)}.${p(ms % 1000, 3)}`; };
let vtt = "WEBVTT\n\n", off = 0; const chapters = [], chapterJson = []; const script = [];
for (const p of parts) {
  for (const c of p.cues) {
    if (c.chapter) { chapters.push(`${Math.floor((off + c.at) / 60)}:${String(Math.floor((off + c.at) % 60)).padStart(2, "0")}  ${c.chapter}`); chapterJson.push({ t: Math.floor(off + c.at), title: c.chapter }); }
    script.push(c.text);
    const sents = c.text.match(/[^.!?]+[.!?]+/g)?.map((s) => s.trim()) ?? [c.text];
    const n = sents.reduce((a, s) => a + s.length, 0); let t = off + c.at;
    for (const s of sents) { const d = (c.dur * s.length) / n; vtt += `${ts(t)} --> ${ts(t + d)}\n${s}\n\n`; t += d; }
  }
  off += p.total;
}
writeFileSync(join(OUT_DIR, "merchant-bloom-walkthrough.vtt"), vtt);
writeFileSync(join(OUT_DIR, "chapters.txt"), chapters.join("\n") + "\n");
writeFileSync(join(OUT_DIR, "chapters.json"), JSON.stringify(chapterJson, null, 2) + "\n");
writeFileSync(join(OUT_DIR, "narration-script.txt"), script.join("\n\n") + "\n");
console.log(`total ${off.toFixed(1)}s\n` + chapters.join("\n"));
