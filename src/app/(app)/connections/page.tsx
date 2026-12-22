import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, Stat } from "@/components/ui";
import { dateOnly, dateTime, periodLabel, words } from "@/lib/format";
import { FeedCard, type FeedRow, type FeedSettings } from "./FeedCard";
import { markTested, saveRoute } from "./actions";

export const metadata: Metadata = { title: "Connections" };
/** "Fetch now" reads all pages before it answers. */
export const maxDuration = 60;
type Row = { program_id: string; processor: string; program: string; route: string; live_status: string; api_status: string; layouts: number; last_good_at: string | null; last_period: string | null; due_by: string | null; stale: boolean; active_merchants: number; tested_at: string | null; test_evidence: string | null; fallback: string | null; expected_every_days: number };

export default async function Connections() {
  const s = await requireRole("owner", "staff");
  const sb = await createClient();
  const [{ data, error }, { data: blockers }, { data: feeds }, { data: settings }] = await Promise.all([sb.rpc("connection_health"), sb.rpc("switch_blockers"), sb.rpc("feed_status"),
    s.isPrivateOwner ? sb.from("processor_feeds").select("*") : Promise.resolve({ data: [] })]);
  const rows = (data ?? []) as Row[]; const live = rows.filter((r) => r.live_status === "live"); const ready = live.filter((r) => r.tested_at).length;
  const block = (blockers ?? []) as { mid: string; dba_name: string; processor: string; program: string; reason: string }[];
  return (
    <>
      <PageHeader title="Connections" description="How each program's statements arrive, when the last good file came in, and what to do when one is late." />
      {error && <Alert tone="red">{error.message}</Alert>}
      <div className="grid grid-cols-2 gap-4 lg:grid-cols-4">
        <Stat label="Programs" value={rows.length} hint={`${live.length} live`} /><Stat label="Route tested" value={`${ready}/${live.length}`} hint="Live programs" />
        <Stat label="Late files" value={live.filter((r) => r.stale).length} hint="Past the expected date" /><Stat accent label="Accounts not ready" value={block.length} hint="Block the switch-over" />
      </div>
      <Card className="mt-6" padded={false}><DataTable head={["Program", "Route", "Last good file", "Test", ...(s.isOwner ? [""] : [])]} empty="No programs yet" rowKeys={rows.map((r) => r.program_id)} rows={rows.map((r) => [
        <><span className="font-medium text-slate-900">{r.processor}</span><Muted>{r.program} · {r.active_merchants} active account(s)</Muted></>,
        <>{words(r.route)} <Badge tone={r.live_status === "live" ? "green" : "gray"}>{r.live_status}</Badge><Muted>API access: {words(r.api_status)} · {r.layouts} layout(s)</Muted></>,
        <>{r.last_period ? periodLabel(r.last_period) : "None yet"} {r.live_status === "live" && r.stale && <Badge tone="red">late</Badge>}<Muted>{r.due_by ? `next due ${dateOnly(r.due_by.slice(0, 10))}` : `every ${r.expected_every_days} days`}</Muted>{r.stale && r.fallback && <Muted>Fallback: {r.fallback}</Muted>}</>,
        r.tested_at ? <><Badge tone="green">tested</Badge><Muted>{dateTime(r.tested_at)}: {r.test_evidence}</Muted></> : <Badge tone="amber">not tested</Badge>,
        ...(s.isOwner ? [<details key="e" className="text-sm"><summary className="cursor-pointer text-emerald-700">Change</summary><div className="mt-2 w-64 space-y-4">
          <ActionForm action={saveRoute.bind(null, r.program_id)} submit="Save" variant="secondary" resetOnOk={false}>
            <Field label="Route"><Select name="route" options={[["file", "File"], ["api", "API"], ["both", "API with file fallback"]]} defaultValue={r.route} /></Field><Field label="Status"><Select name="live" options={["live", "pending", "prospect"]} defaultValue={r.live_status} /></Field>
            <Field label="API access"><Select name="api" options={["not_requested", "requested", "confirmed", "refused"]} defaultValue={r.api_status} /></Field><Field label="Expect a file every (days)" type="number" name="every" min={1} max={400} defaultValue={r.expected_every_days} /><Field label="Fallback" name="fallback" defaultValue={r.fallback ?? ""} />
          </ActionForm>
          <ActionForm action={markTested.bind(null, r.program_id)} submit="Record test" variant="secondary"><Field label="What was tested" name="evidence" required placeholder="Oct file, control total matched" /></ActionForm></div></details>] : [])])} /></Card>
      <FeedCard programs={rows} feeds={(feeds ?? []) as FeedRow[]} settings={(settings ?? []) as FeedSettings[]} isOwner={s.isOwner} isPrivateOwner={s.isPrivateOwner} />
      <Card className="mt-6" title="Accounts that block the switch-over" description="Every active account needs a program with a tested route." padded={false}><DataTable head={["Account", "Program", "Reason"]} empty="Every active account has a tested route" rows={block.map((b) => [<>{b.dba_name}<Muted>{b.mid}</Muted></>, <>{b.processor}<Muted>{b.program}</Muted></>, b.reason])} /></Card>
    </>
  );
}
