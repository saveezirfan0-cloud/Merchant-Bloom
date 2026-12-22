import { timingSafeEqual } from "node:crypto";
import { NextRequest } from "next/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { pollMailboxes } from "@/lib/server/mailbox";
import { dispatchOutbox } from "@/lib/server/mailer";
import { sealPending } from "@/lib/server/seal";
import { runSteps } from "@/lib/server/steps";
import { syncDocusign } from "@/lib/server/docusign";
import { syncCalendars } from "@/lib/server/calendar-sync";
import { syncSheets } from "@/lib/server/drive";
import { syncFeeds } from "@/lib/server/feeds";
import { sha256 } from "@/lib/server/crypto";
import { env } from "@/lib/env";

export const dynamic = "force-dynamic";
export const maxDuration = 60;

/** The one scheduled job, every 5 minutes. Each step stands alone: a failure is recorded and the others still run. */
async function tick(req: NextRequest) {
  const secret = process.env.CRON_SECRET, given = req.headers.get("authorization") ?? "";
  if (!secret || secret.length < 24 || !env.hasServiceRoleKey()) return new Response("Not configured", { status: 503 });
  if (!timingSafeEqual(Buffer.from(sha256(given)), Buffer.from(sha256(`Bearer ${secret}`)))) return new Response("Not allowed", { status: 401 });
  const admin = createAdminClient();
  const must = async (p: PromiseLike<{ data: unknown; error: { message: string } | null }>) => { const { data, error } = await p; if (error) throw new Error(error.message); return data; };
  const steps: [string, () => Promise<unknown>][] = [
    ["monitors", () => must(admin.rpc("run_monitors"))],
    ["docusign", () => syncDocusign(admin)],
    ["workbook", () => syncSheets(admin)],
    ["feeds", () => syncFeeds(admin)],
    ["work", () => must(admin.rpc("run_work_monitors"))],
    ["digests", () => must(admin.rpc("queue_digests", { p_now: new Date().toISOString() }))],
    ["mail", () => dispatchOutbox(admin)],
    ["calendars", () => syncCalendars(admin)],
    // These two read what outsiders sent, so they come last. A long mailbox backlog gets the time that is left.
    ["seal", async () => { const r = await sealPending(admin); if (r.errors.length) throw new Error(r.errors[0]); return r; }],
    ["mailbox", async () => { const r = await pollMailboxes(admin); const bad = r.filter((x) => x.error).length; if (bad) throw new Error(`${bad} mailbox(es) could not be read`); return { mailboxes: r.length, unread: r.reduce((a, x) => a + Number(x.unread ?? 0), 0) }; }],
  ];
  const { out, failed } = await runSteps(steps);
  await admin.rpc("record_heartbeat", { p_job: "tick", p_ok: !failed.length, p_error: failed.length ? `Failed: ${failed.join(", ")}` : null, p_details: out });
  return Response.json({ ok: !failed.length, ...out }, { status: failed.length ? 500 : 200 });
}
export const GET = tick;
export const POST = tick;
