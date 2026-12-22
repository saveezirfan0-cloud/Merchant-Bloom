import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { DataTable, Muted } from "@/components/fields";
import { RangeForm } from "@/components/RangeForm";
import { Alert, Badge, Card, PageHeader, TextLink } from "@/components/ui";
import { money } from "@/lib/format";
import { monthRange } from "@/lib/range";
export const metadata: Metadata = { title: "Cost by location" };
type Row = { merchant_id: string; mid: string; dba_name: string; location_name: string | null; retained: number; service_cost: number; contribution: number };
export default async function Locations({ searchParams }: { searchParams: Promise<{ from?: string; to?: string }> }) {
  await requireRole("owner"); const r = monthRange(await searchParams);
  const { data, error } = await (await createClient()).rpc("location_contribution", { p_from: r.from, p_to: r.to }); const rows = (data ?? []) as Row[]; const bad = rows.filter((x) => Number(x.contribution) < 0);
  return (<><PageHeader title="Cost by location" description="What the company keeps from each location after the service costs recorded for it. Lowest first." actions={<RangeForm from={r.fromM} to={r.toM} />} />
    {error && <Alert tone="red">{error.message}</Alert>}{!!bad.length && <Alert tone="amber" title={`${bad.length} location(s) cost more to serve than they bring in`}>Review pricing or service before deciding anything. The CRM changes nothing by itself.</Alert>}
    <Card className="mt-4" padded={false}><DataTable head={["Location", ">Retained", ">Service cost", ">Left over", ""]} empty="No figures in this range" rows={rows.map((x) => [<><TextLink href={`/merchants/${x.merchant_id}`}>{x.dba_name}</TextLink><Muted>{x.mid}{x.location_name && ` · ${x.location_name}`}</Muted></>, money(x.retained), money(x.service_cost), money(x.contribution), Number(x.contribution) < 0 ? <Badge key="b" tone="red">below cost</Badge> : null])} /></Card>
    <p className="mt-3 text-sm text-slate-600">Add service costs on <TextLink href="/profit">Owner profit</TextLink>.</p></>);
}
