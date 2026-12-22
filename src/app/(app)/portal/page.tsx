import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Select } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, input } from "@/components/ui";
import { dateTime, money, periodLabel } from "@/lib/format";
import { sendRequest } from "./actions";
export const metadata: Metadata = { title: "My account" };
type P = { dba_name: string; mid: string; status: string; city: string | null; state: string | null; brand: { name: string; color: string | null } | null; activity: { period: string; volume: number | null; transactions: number | null }[]; terminals: { serial: string; model: string | null; status: string }[]; requests: { ref: string; subject: string; status: string; created_at: string }[] };
export default async function Portal() {
  await requireRole("merchant");
  const { data } = await (await createClient()).rpc("my_merchant_portal"); const p = data as P | null;
  if (!p) return <Alert tone="amber" title="No account linked">Ask Merchant Bloom to link your login to your account.</Alert>;
  return (<><PageHeader eyebrow={p.brand ? <span style={{ color: p.brand.color ?? undefined }}>{p.brand.name}</span> : undefined} title={p.dba_name} description={`Merchant ID ${p.mid}${p.city ? ` · ${p.city}, ${p.state ?? ""}` : ""}`} actions={<Badge tone={p.status === "active" ? "green" : "gray"}>{p.status}</Badge>} />
    <div className="grid gap-6 lg:grid-cols-3"><div className="space-y-6 lg:col-span-2">
      <Card title="Processing activity" padded={false}><DataTable head={["Month", ">Sales volume", ">Transactions"]} empty="No activity to show yet" rows={p.activity.map((a) => [periodLabel(a.period), money(a.volume), Number(a.transactions ?? 0).toLocaleString("en-US")])} /></Card>
      <Card title="Your requests" padded={false}><DataTable head={["Request", "Status", "Sent"]} empty="No requests yet" rows={p.requests.map((r) => [<>{r.subject}<div className="text-xs text-slate-500">{r.ref}</div></>, <Badge key="s" tone={r.status === "resolved" ? "green" : "blue"}>{r.status}</Badge>, dateTime(r.created_at)])} /></Card></div>
      <div className="space-y-6"><Card title="Ask for help" description="Please leave out card and bank account numbers."><ActionForm action={sendRequest} submit="Send"><Field label="About"><Select name="kind" options={["support", "dispute", "equipment"]} /></Field><Field label="Subject" name="subject" required minLength={3} /><Field label="Details"><textarea name="body" rows={4} required className={input} /></Field></ActionForm></Card>
        <Card title="Terminals"><ul className="space-y-1.5 text-sm">{p.terminals.map((t) => <li key={t.serial}>{t.model ?? "Terminal"} <span className="font-mono text-xs">{t.serial}</span> <Badge>{t.status}</Badge></li>)}{!p.terminals.length && <li className="text-slate-500">None on file</li>}</ul></Card></div></div></>);
}
