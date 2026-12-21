import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { DataTable, Muted } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, TextLink, button, input } from "@/components/ui";
import { money, periodLabel, words } from "@/lib/format";

export const metadata: Metadata = { title: "Account activity" };
type Row = { kind: string; processor: string; merchant_id: string | null; mid: string | null; dba_name: string | null; period: string; volume: number | null; baseline: number | null; change_pct: number | null; note: string };

export default async function Activity({ searchParams }: { searchParams: Promise<{ period?: string }> }) {
  await requireRole("owner", "staff");
  const { period } = await searchParams; const p = /^\d{4}-\d{2}$/.test(period ?? "") ? `${period}-01` : null;
  const { data, error } = await (await createClient()).rpc("activity_review", { p_period: p });
  const rows = (data ?? []) as Row[], feeds = rows.filter((r) => !r.merchant_id), accts = rows.filter((r) => r.merchant_id);
  return (
    <>
      <PageHeader title="Account activity" description="Missing files are checked first, so a late feed is never mistaken for lost merchants."
        actions={<form className="flex gap-2"><input type="month" name="period" defaultValue={period} aria-label="Month" className={input} /><button className={button("secondary")}>Show</button></form>} />
      {error && <Alert tone="red">{error.message}</Alert>}
      {!!feeds.length && <Card title="Feed problems" description="Accounts on these feeds are not judged until the file arrives." padded={false} className="mb-6"><DataTable head={["Feed", "Month", "What happened"]} rows={feeds.map((r) => [r.processor, periodLabel(r.period), r.note])} /></Card>}
      <Card title="Accounts to look at" padded={false}><DataTable head={["Account", "Signal", ">Volume", ">Usual", ">Change", "Why"]} empty="No unusual accounts for this month" rows={accts.map((r) => [
        <><TextLink href={`/merchants/${r.merchant_id}`}>{r.dba_name}</TextLink><Muted>{r.mid} · {r.processor}</Muted></>, <Badge key="k" tone={r.kind === "inactive" ? "red" : "amber"}>{words(r.kind)}</Badge>, money(r.volume), money(r.baseline), r.change_pct === null ? "—" : `${r.change_pct}%`, r.note])} /></Card>
    </>
  );
}
