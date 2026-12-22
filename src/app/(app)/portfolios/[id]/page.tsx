import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, Stat, TextLink, button, input } from "@/components/ui";
import { payback } from "@/lib/compare";
import { money } from "@/lib/format";
import { deletePortfolio, importAccounts, setAccount } from "../actions";
export const metadata: Metadata = { title: "Portfolio" };
type Acc = { id: number; mid: string; dba_name: string; monthly_residual: number; verified: boolean; transfer_right: boolean; evidence: string | null };
export default async function Portfolio({ params }: { params: Promise<{ id: string }> }) {
  await requireRole("owner"); const { id } = await params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) notFound();
  const sb = await createClient();
  const [{ data: p }, { data }] = await Promise.all([sb.from("portfolios").select("*").eq("id", id).maybeSingle(), sb.from("portfolio_accounts").select("*").eq("portfolio_id", id).order("monthly_residual", { ascending: false }).limit(1000)]);
  if (!p) notFound();
  const rows = (data ?? []) as Acc[], sum = (l: Acc[]) => l.reduce((a, r) => a + Number(r.monthly_residual), 0), good = rows.filter((r) => r.verified && r.transfer_right), claimed = sum(rows), usable = sum(good);
  const months = payback(Number(p.asking_price), usable, Number(p.attrition_pct), Number(p.monthly_cost)), top = good.length ? Math.max(...good.map((r) => Number(r.monthly_residual))) / usable : 0;
  // A MID we already have is worth knowing about; it is shown, never merged.
  const have = new Set<string>();
  for (let i = 0; i < rows.length; i += 200) for (const m of (await sb.from("merchants").select("mid").in("mid", rows.slice(i, i + 200).map((r) => r.mid))).data ?? []) have.add(m.mid);
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/portfolios">Portfolio purchase</TextLink>} title={p.name} description={p.notes ?? `Asking ${money(p.asking_price)}`} actions={<form action={deletePortfolio.bind(null, id)}><button className={button("ghost")}>Delete</button></form>} />
      <div className="grid grid-cols-2 gap-4 lg:grid-cols-4"><Stat label="Seller's stated income" value={money(claimed)} hint={`${rows.length} account(s), per month`} /><Stat accent label="Income that counts" value={money(usable)} hint={`${good.length} verified with a transfer right`} /><Stat label="Left out" value={money(claimed - usable)} hint="Unverified, or cannot be transferred" /><Stat label="Pays back in" value={months ? `${months} months` : "Not on this income"} hint={`${Number(p.attrition_pct)}% attrition, ${money(p.monthly_cost)} cost a month`} /></div>
      {top > 0.25 && <div className="mt-4"><Alert tone="amber" title={`One account is ${Math.round(top * 100)}% of the income that counts`}>Losing it would change the result.</Alert></div>}
      <div className="mt-6 grid gap-6 lg:grid-cols-3"><Card className="lg:col-span-2" title="Accounts" padded={false}><DataTable head={["Account", ">A month", "Counts?", "Evidence"]} empty="Import the seller's list" rowKeys={rows.map((r) => r.id)} rows={rows.map((r) => [<>{r.dba_name}<Muted>{r.mid}</Muted>{have.has(r.mid) && <Badge tone="blue">already in our CRM</Badge>}</>, money(r.monthly_residual), r.verified && r.transfer_right ? <Badge key="y" tone="green">yes</Badge> : <Badge key="n" tone="amber">{!r.verified && !r.transfer_right ? "unverified, no transfer right" : !r.verified ? "unverified" : "no transfer right"}</Badge>,
          <ActionForm key="f" action={setAccount.bind(null, id, r.id)} submit="Save" variant="secondary" resetOnOk={false} className="space-y-1.5 text-xs"><input name="evidence" defaultValue={r.evidence ?? ""} placeholder="Statement, agreement clause…" aria-label="Evidence" className={input + " text-xs"} /><Check name="verified" defaultChecked={r.verified}>Income verified</Check><Check name="transfer_right" defaultChecked={r.transfer_right}>Can be transferred</Check></ActionForm>])} /></Card>
        <Card title="Import the seller's list" description="CSV with MID, DBA name, monthly residual and, if known, transfer right."><ActionForm action={importAccounts.bind(null, id)} submit="Import"><Field label="File"><input type="file" name="file" accept=".csv,text/csv" required className="block w-full text-sm" /></Field></ActionForm></Card></div>
    </>
  );
}
