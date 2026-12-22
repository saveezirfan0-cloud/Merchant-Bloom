import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field } from "@/components/fields";
import { Card, PageHeader, TextLink, input } from "@/components/ui";
import { dateOnly, money } from "@/lib/format";
import { addPortfolio } from "./actions";
export const metadata: Metadata = { title: "Portfolio purchase" };
export default async function Portfolios() {
  await requireRole("owner");
  const { data } = await (await createClient()).from("portfolios").select("id, name, asking_price, created_at").order("created_at", { ascending: false });
  return (<><PageHeader title="Portfolio purchase" description="Weigh up a book of accounts before buying it. This is a separate workspace: nothing here becomes a live merchant." />
    <div className="grid gap-6 lg:grid-cols-3"><Card className="lg:col-span-2" padded={false}><DataTable head={["Portfolio", ">Asking price", "Added"]} empty="No portfolios yet" rows={(data ?? []).map((p) => [<TextLink key="n" href={`/portfolios/${p.id}`}>{p.name}</TextLink>, money(p.asking_price), dateOnly(p.created_at)])} /></Card>
      <Card title="New portfolio"><ActionForm action={addPortfolio} submit="Create"><Field label="Name" name="name" required /><Field label="Asking price" name="asking_price" inputMode="decimal" required /><Field label="Monthly attrition %" name="attrition_pct" inputMode="decimal" defaultValue="1.5" /><Field label="Monthly cost to run" name="monthly_cost" inputMode="decimal" defaultValue="0" /><Field label="Notes"><textarea name="notes" rows={2} className={input} /></Field></ActionForm></Card></div></>);
}
