"use server";
import { requirePrivateOwner, requireRole } from "@/lib/auth";
import { allowRate } from "@/lib/audit";
import { env } from "@/lib/env";
import { type FormState, badNumber, num, opt, revalidate, rpc, str } from "@/lib/form";
import { toPeriod } from "@/lib/format";
import { FeedError, runFeed, testFeed, type Feed } from "@/lib/server/feeds";
import { createAdminClient } from "@/lib/supabase/admin";
import { createClient } from "@/lib/supabase/server";

export async function saveRoute(programId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "every");
  if (bad) return { error: bad };
  return rpc("set_connection_route", { p_program_id: programId, p_route: str(fd, "route"), p_live: str(fd, "live"), p_api: str(fd, "api"), p_every: num(fd, "every") ?? 35, p_fallback: opt(fd, "fallback", 500) }, "Saved.", ["/connections"]);
}
export async function markTested(programId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("mark_route_tested", { p_program_id: programId, p_evidence: str(fd, "evidence", 500) }, "Test recorded.", ["/connections"]);
}

const COLUMNS = ["mid", "amount", "dba_name", "volume", "transactions", "line_type", "source_line_id", "earned_at", "period"];
export async function saveFeed(programId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requirePrivateOwner();
  const bad = badNumber(fd, "every_hours");
  if (bad) return { error: bad };
  const texts = Object.fromEntries(["auth", "body", "paging", "period_param", "period_format", "amount_unit"].map((k) => [k, str(fd, k, 60)])), paging = texts.paging;
  return rpc("save_feed", { p_program_id: programId, p: {
    ...texts, enabled: fd.get("enabled") === "on", url: str(fd, "url", 501), rows_path: texts.body === "json" ? opt(fd, "rows_path", 120) : null, every_hours: num(fd, "every_hours") ?? 24,
    auth_header: texts.auth === "header" ? str(fd, "auth_header", 60) : null, page_param: paging === "none" ? null : str(fd, "page_param", 60), cursor_path: paging === "cursor" ? opt(fd, "cursor_path", 120) : null,
    fields: Object.fromEntries(COLUMNS.map((c) => [c, str(fd, `f_${c}`, 120)]).filter(([, v]) => v)),
  } }, "Saved. Test the connection next.", ["/connections"]);
}
export async function testConnection(programId: string, _p: FormState): Promise<FormState> {
  await requirePrivateOwner();
  const sb = await createClient();
  if (!(await allowRate(sb, "feed_test", 10, 600))) return { error: "Too many tests in a short time. Wait a few minutes." };
  const { data, error } = await sb.rpc("feed_test_settings", { p_program_id: programId });
  if (error) return { error: error.message };
  try { return { ok: await testFeed(data as Feed, { ms: 20_000 }) }; } catch (x) { return { error: x instanceof FeedError ? x.message : "The test failed on our side. Nothing was saved." }; }
}
export async function fetchNow(programId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const period = toPeriod(str(fd, "period", 10));
  if (!period) return { error: "Choose the month." };
  if (!env.hasServiceRoleKey()) return { error: "The server is not set up for pulls yet." };
  const sb = await createClient();
  if (!(await allowRate(sb, "feed_fetch", 10, 600))) return { error: "Too many pulls in a short time. Wait a few minutes." };
  const { data: run, error } = await sb.rpc("start_feed_run", { p_program_id: programId, p_period: period });
  if (error) return { error: error.message };
  try {
    const admin = createAdminClient(), { data } = await admin.rpc("feed_payload", { p_run: run });
    const r = await runFeed(admin, data as Feed & { run: string });
    revalidate("/connections", "/imports", "/residuals", "/dashboard", "/exceptions");
    return ["done", "same", "empty"].includes(r.outcome) ? { ok: r.message } : { error: r.message };
  } catch { return { error: "The pull stopped halfway. Nothing was saved. Try again in a few minutes." }; }
}
