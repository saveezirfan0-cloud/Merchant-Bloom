import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { DataTable } from "@/components/fields";
import { Card, PageHeader, Stat } from "@/components/ui";
import { money, periodLabel } from "@/lib/format";
export const metadata: Metadata = { title: "My commissions" };
export default async function MyCommissions() {
  await requireRole("owner", "staff");
  const { data } = await (await createClient()).rpc("my_commissions");
  const rows = (data ?? []) as { period: string; earned: number; paid: number; references_: string[] | null }[]; const t = (k: "earned" | "paid") => rows.reduce((a, r) => a + Number(r[k]), 0);
  return (<><PageHeader title="My commissions" description="What you earned, by month, and what has been paid. Only you and the owner see this." />
    <div className="grid gap-4 sm:grid-cols-3"><Stat label="Earned" value={money(t("earned"))} /><Stat label="Paid" value={money(t("paid"))} /><Stat accent label="Still due" value={money(t("earned") - t("paid"))} /></div>
    <Card className="mt-6" padded={false}><DataTable head={["Month", ">Earned", ">Paid", "Payment reference"]} empty="No commissions yet" rows={rows.map((r) => [periodLabel(r.period), money(r.earned), money(r.paid), (r.references_ ?? []).filter(Boolean).join(", ") || "—"])} /></Card></>);
}
