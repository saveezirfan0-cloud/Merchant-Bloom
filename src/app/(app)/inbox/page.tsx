import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { EnableAlerts } from "@/components/DesktopAlerts";
import { DataTable, Muted } from "@/components/fields";
import { Pager, pageOf } from "@/components/Pager";
import { Badge, Card, PageHeader, TextLink, button } from "@/components/ui";
import { dateTime } from "@/lib/format";
import { DELIVERY } from "@/lib/alerts";
import { readAlert } from "../my-day/actions";

export const metadata: Metadata = { title: "Alerts" };
const SIZE = 50;

export default async function Inbox({ searchParams }: { searchParams: Promise<{ all?: string; page?: string }> }) {
  await requireRole("owner", "staff");
  const sp = await searchParams, page = pageOf(sp.page);
  let q = (await createClient()).from("alerts").select("id, title, detail, severity, href, created_at, read_at, resolved_at, alert_deliveries(channel, status)", { count: "exact" }).order("id", { ascending: false }).range((page - 1) * SIZE, page * SIZE - 1);
  if (!sp.all) q = q.is("read_at", null).is("resolved_at", null);
  const { data, count } = await q;
  return (
    <>
      <PageHeader title="Alerts" description="Assignments, deadlines and things that went wrong. An alert clears by itself when the cause is fixed." actions={<><EnableAlerts /><TextLink href={sp.all ? "/inbox" : "/inbox?all=1"}>{sp.all ? "Only open" : "Show earlier ones"}</TextLink></>} />
      <Card padded={false}><DataTable head={["Alert", "When", ""]} rowKeys={(data ?? []).map((a) => a.id)} empty="Nothing is waiting for you" rows={(data ?? []).map((a) => [
        <div key="t"><Badge tone={a.severity === "critical" ? "red" : a.severity === "warning" ? "amber" : "blue"}>{a.severity}</Badge> {a.href ? <TextLink href={a.href}>{a.title}</TextLink> : <span className="font-medium">{a.title}</span>}<Muted>{a.detail}</Muted></div>,
        <div key="w" className="text-xs">{dateTime(a.created_at)}{(a.alert_deliveries ?? []).map((d) => <Muted key={d.channel}>{DELIVERY[`${d.channel}:${d.status}`]}</Muted>)}</div>, a.resolved_at ? <Badge key="r" tone="green">cleared</Badge> : a.read_at ? <Badge key="r">read</Badge> : <form key="r" action={async () => { "use server"; await readAlert(a.id); }}><button className={button("ghost", "px-2 py-1 text-xs")}>Mark read</button></form>])} />
        <Pager path="/inbox" query={sp} page={page} size={SIZE} total={count ?? 0} /></Card>
    </>
  );
}
