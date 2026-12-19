/**
 * Builds the narrated tutorial videos shown in the first-login popup:
 *   public/tutorial/{team,partner}-tour.{mp4,vtt,jpg}
 *
 * 1. Synthesises each scene's narration with Piper (offline neural TTS).
 * 2. Records the real app in Chromium (Playwright) with a visible cursor,
 *    holding each scene for as long as its narration lasts.
 * 3. Mixes the narration onto the recording with ffmpeg and writes captions.
 *
 * Run against a freshly seeded demo database (never production data):
 *   BASE_URL=http://localhost:3000 SUPABASE_URL=http://127.0.0.1:54321 SUPABASE_ANON_KEY=... \
 *   PIPER_BIN=/path/to/piper PIPER_VOICE=/path/to/en_US-lessac-high.onnx \
 *   node scripts/tutorial/record-tutorial.mjs [team|partner]
 * Needs: playwright, ffmpeg/ffprobe on PATH, piper (pip install piper-tts) and a voice
 * from huggingface.co/rhasspy/piper-voices. Note: the team tour imports a sample file and
 * approves a correction, so reset the demo data afterwards.
 */
import { chromium } from "playwright";
import { createClient } from "@supabase/supabase-js";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { AUDIO_OUT, PIPER_ARGS, VOICE_FX } from "./voice.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const BASE = process.env.BASE_URL || "http://localhost:3000";
const PASSWORD = process.env.DEMO_PASSWORD || "BloomDemo!2026";
const { SUPABASE_URL, SUPABASE_ANON_KEY, PIPER_BIN, PIPER_VOICE } = process.env;
if (!SUPABASE_URL || !SUPABASE_ANON_KEY || !PIPER_BIN || !PIPER_VOICE) {
  console.error("Set SUPABASE_URL, SUPABASE_ANON_KEY, PIPER_BIN and PIPER_VOICE."); process.exit(1);
}
const outDir = join(root, "public", "tutorial");
mkdirSync(outDir, { recursive: true });
const work = mkdtempSync(join(tmpdir(), "mb-tutorial-"));
const W = 1440, H = 900;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function run(cmd, args, input) {
  const r = spawnSync(cmd, args, { input, encoding: input ? "utf8" : undefined, maxBuffer: 1 << 26 });
  if (r.status !== 0) throw new Error(`${cmd} failed: ${r.stderr?.toString().slice(-2000)}`);
  return r.stdout?.toString() ?? "";
}
const duration = (file) => Number(run("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", file]).trim());

async function signIn(email) {
  const sb = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, { auth: { persistSession: false } });
  const { error } = await sb.auth.signInWithPassword({ email, password: PASSWORD });
  if (error) throw error;
  return sb;
}

// ---------------------------------------------------------------- recorder ---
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

async function record(kind, email, scenes, prepare) {
  // Narration first, so each scene knows how long to stay on screen.
  for (const [i, s] of scenes.entries()) {
    s.wav = join(work, `${kind}-${i}.wav`);
    run(PIPER_BIN, ["-m", PIPER_VOICE, "-f", s.wav, ...PIPER_ARGS], s.say);
    s.dur = duration(s.wav);
  }
  const ctx0 = await chromium.launch();
  // Sign in off camera and dismiss the first-login popup, so the video starts on the dashboard.
  const pre = await ctx0.newContext({ viewport: { width: W, height: H } });
  const p0 = await pre.newPage();
  await p0.goto(`${BASE}/login`);
  await p0.fill("#email", email); await p0.fill("#password", PASSWORD);
  await Promise.all([p0.waitForURL(/\/dashboard/), p0.click("button[type=submit]")]);
  const close = p0.getByRole("button", { name: "Close tutorial" });
  await close.waitFor({ timeout: 5000 }).catch(() => {});
  if (await close.count()) await close.click();
  const state = await pre.storageState();
  await pre.close();
  const ctxData = await prepare?.();

  const ctx = await ctx0.newContext({ viewport: { width: W, height: H }, storageState: state,
    recordVideo: { dir: work, size: { width: W, height: H } } });
  await ctx.addInitScript(CURSOR_JS);
  const page = await ctx.newPage();
  const t0 = Date.now();
  await page.goto(`${BASE}/dashboard`);
  await page.waitForLoadState("networkidle");
  await page.mouse.move(W / 2, H / 2);
  await sleep(600);
  const start = (Date.now() - t0) / 1000;

  const h = {
    page, data: ctxData,
    async go(path) { await page.goto(`${BASE}${path}`); await page.waitForLoadState("networkidle"); },
    async point(locator) {
      const box = await locator.first().boundingBox();
      if (!box) return;
      await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2, { steps: 28 });
      await sleep(250);
    },
    async click(locator) { await h.point(locator); await locator.first().click(); await page.waitForLoadState("networkidle"); },
    async type(locator, text) { await h.click(locator); await locator.first().pressSequentially(text, { delay: 70 }); },
    async scroll(dy) { for (let i = 0; i < 12; i++) { await page.mouse.wheel(0, dy / 12); await sleep(40); } },
  };

  const cues = [];
  for (const s of scenes) {
    const at = (Date.now() - t0) / 1000 - start;
    s.at = at;
    await s.act(h);
    const until = t0 + (start + at + s.dur + 0.7) * 1000;
    while (Date.now() < until) await sleep(50);
    cues.push({ at, dur: s.dur, text: s.say });
  }
  await sleep(800);
  const total = (Date.now() - t0) / 1000 - start;
  const video = page.video();
  await page.close(); await ctx.close(); await ctx0.close();
  const webm = await video.path();

  // Mix narration: each clip delayed to its scene start.
  const mix = join(work, `${kind}-mix.wav`);
  const args = ["-y"];
  scenes.forEach((s) => args.push("-i", s.wav));
  const chains = scenes.map((s, i) => `[${i}]adelay=${Math.round(s.at * 1000)}:all=1[a${i}]`).join(";");
  args.push("-filter_complex", `${chains};${scenes.map((_, i) => `[a${i}]`).join("")}amix=inputs=${scenes.length}:normalize=0,${VOICE_FX},apad[out]`,
    "-map", "[out]", "-t", total.toFixed(2), "-ar", "48000", "-c:a", "pcm_s16le", mix);
  run("ffmpeg", args);

  const mp4 = join(outDir, `${kind}-tour.mp4`);
  run("ffmpeg", ["-y", "-ss", start.toFixed(2), "-i", webm, "-i", mix, "-t", total.toFixed(2),
    "-map", "0:v", "-map", "1:a", "-c:v", "libx264", "-preset", "slow", "-crf", "27", "-tune", "stillimage",
    "-pix_fmt", "yuv420p", "-r", "25", ...AUDIO_OUT, "-movflags", "+faststart", mp4]);
  run("ffmpeg", ["-y", "-ss", "0.8", "-i", mp4, "-frames:v", "1", "-q:v", "4", join(outDir, `${kind}-tour.jpg`)]);
  writeFileSync(join(outDir, `${kind}-tour.vtt`), vtt(cues));
  console.log(`${kind}: ${total.toFixed(1)}s → ${mp4}`);
}

// Captions: split each scene's narration into sentences, timed by length.
function vtt(cues) {
  const ts = (t) => { const ms = Math.max(0, Math.round(t * 1000)); const h = String(Math.floor(ms / 3600000)).padStart(2, "0");
    const m = String(Math.floor(ms / 60000) % 60).padStart(2, "0"); const s = String(Math.floor(ms / 1000) % 60).padStart(2, "0");
    return `${h}:${m}:${s}.${String(ms % 1000).padStart(3, "0")}`; };
  let out = "WEBVTT\n\n";
  for (const c of cues) {
    const parts = c.text.match(/[^.!?]+[.!?]+/g)?.map((p) => p.trim()) ?? [c.text];
    const chars = parts.reduce((n, p) => n + p.length, 0);
    let t = c.at;
    for (const p of parts) {
      const d = (c.dur * p.length) / chars;
      out += `${ts(t)} --> ${ts(t + d)}\n${p}\n\n`;
      t += d;
    }
  }
  return out;
}

// ------------------------------------------------------------------ scripts ---
async function teamTour() {
  // A staff proposal waiting for approval, so the Approvals scene has something to show.
  const prepare = async () => {
    const staff = await signIn("staff.demo@example.com");
    const { data: line } = await staff.from("residuals_view").select("id").eq("mid", "841000016632").eq("period", "2026-11-01").eq("line_type", "residual").single();
    const { error } = await staff.rpc("request_correction", { p_line_id: line.id, p_amount: 512.4, p_reason: "Processor credit memo CM-2291: chargeback reversal" });
    if (error && !/pending/i.test(error.message)) throw error;
    return { lineId: line.id };
  };
  const scenes = [
    { say: "Welcome to Merchant Bloom. This short tour shows you where everything lives. The dashboard gives you the latest month at a glance: total residuals, what each ISO partner earns, the house share, and a twelve month trend.",
      act: async (h) => { await h.point(h.page.getByText(/(Residuals|Your payouts) by month/)); await h.scroll(450); await sleep(1500); await h.scroll(-450); } },
    { say: "Merchants lists every account with its M I D, processor, ISO partner and split. Search by name or M I D to jump straight to one.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Merchants" })); await h.type(h.page.locator("input[name=q]"), "Aspen"); await h.page.keyboard.press("Enter"); await h.page.waitForLoadState("networkidle"); } },
    { say: "Each merchant page shows its details and every residual month. If one merchant needs a different split, staff propose it here, and it only takes effect once the owner approves it.",
      act: async (h) => { await h.click(h.page.locator("tbody tr a", { hasText: "Aspen Hardware" })); await sleep(1200); await h.point(h.page.getByText("Current split")); } },
    { say: "To add a month, open Imports. Choose the processor's C S V file, pick the processor and the month, and import.",
      act: async (h) => {
        await h.click(h.page.getByRole("link", { name: "Imports" }));
        await h.point(h.page.locator("#file"));
        await h.page.setInputFiles("#file", join(root, "samples", "1_northline_residuals_2026-12.csv"));
        await h.type(h.page.locator("#processor"), "Northline Processing");
        await h.point(h.page.locator("#period")); await h.page.fill("#period", "2026-12");
        await h.click(h.page.locator("button:has-text('Import file')"));
        await h.page.waitForSelector("[data-import-result=done]", { timeout: 20000 });
      } },
    { say: "Every file is checked. The same file can't be imported twice, and a re-exported copy is caught row by row, so nothing is ever counted twice. Separate fee and bonus lines for the same merchant and month are kept.",
      act: async (h) => { await h.point(h.page.locator("[data-import-result=done]")); } },
    { say: "Staff never change money directly. When they correct an amount, it arrives here, in Approvals. The owner checks the reason, then approves or rejects it. Nothing changes for the partner until then.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Approvals" })); await sleep(1500); await h.point(h.page.getByText("CM-2291").first()); await sleep(1200); await h.click(h.page.getByRole("button", { name: "Approve" })); } },
    { say: "On the residual itself, the original imported amount is locked forever. The history shows the correction, who proposed it, who approved it, and why. ISO partners see the same history for their own lines.",
      act: async (h) => { await h.go(`/residuals/${h.data.lineId}`); await h.point(h.page.getByText("Original (as imported)")); await sleep(1500); await h.point(h.page.getByText(/approved by/)); } },
    { say: "Statements gives each ISO partner a clean monthly statement to print, save as a P D F, or export.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Statements" })); await sleep(800); await h.scroll(400); } },
    { say: "The audit log records every change, sign in and download, with who did it and when.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Audit log" })); } },
    { say: "Finally, set up two factor sign in under Your account. The owner can require it for everyone in Settings. You can replay this tour any time from Watch the tutorial, in the sidebar.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Settings" })); await sleep(1200); await h.point(h.page.getByText("Required for everyone")); await sleep(1500); await h.point(h.page.getByRole("button", { name: "Watch the tutorial" })); } },
  ];
  await record("team", "owner.demo@example.com", scenes, prepare);
}

async function partnerTour() {
  const prepare = async () => {
    const alpha = await signIn("iso.alpha.demo@example.com");
    const { data } = await alpha.from("residuals_view").select("id").gt("correction_count", 0).limit(1);
    return { lineId: data?.[0]?.id };
  };
  const scenes = [
    { say: "Welcome to your Merchant Bloom partner portal. Your dashboard shows this month's residuals and your payout, with a twelve month trend.",
      act: async (h) => { await h.point(h.page.getByText(/(Residuals|Your payouts) by month/)); await h.scroll(400); await sleep(1200); await h.scroll(-400); } },
    { say: "Merchants lists only the merchants assigned to you. Other partners' merchants are never visible, not even through a direct link.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Merchants" })); await sleep(800); await h.scroll(350); } },
    { say: "Residuals shows each month, line by line. Open a line to see the original amount, any approved correction, and the reason for it.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Residuals" })); await sleep(1200); if (h.data.lineId) await h.go(`/residuals/${h.data.lineId}`); await h.point(h.page.getByText("History").first()); } },
    { say: "Statements gives you your monthly statement. Print it, save it as a P D F, or download it as a C S V.",
      act: async (h) => { await h.click(h.page.getByRole("link", { name: "Statements" })); await sleep(800); await h.point(h.page.getByRole("link", { name: "CSV" })); } },
    { say: "Your portal is read only, so nothing can be changed by mistake. Set up two factor sign in under Your account to keep it secure. You can replay this tour from Watch the tutorial, in the sidebar.",
      act: async (h) => { await h.point(h.page.getByRole("link", { name: /Your account/ })); await sleep(1500); await h.point(h.page.getByRole("button", { name: "Watch the tutorial" })); } },
  ];
  await record("partner", "iso.alpha.demo@example.com", scenes, prepare);
}

const which = process.argv[2];
if (!which || which === "team") await teamTour();
if (!which || which === "partner") await partnerTour();
