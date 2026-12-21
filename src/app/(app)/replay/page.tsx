import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Alert, Card, PageHeader, Stat, button } from "@/components/ui";
import { money, periodLabel } from "@/lib/format";
import { partnerOptions } from "@/lib/people";
export const metadata: Metadata = { title: "Replay terms" };
type Row = { period: string; merchant_id: string; mid: string; dba_name: string; partner: string | null; base: number; actual_shares: number; replay_shares: number; actual_retained: number; replay_retained: number; difference: number };
export default async function Replay({ searchParams }: { searchParams: Promise<{ p?: string | string[]; pct?: string; ref?: string; iso?: string }> }) {
  await requireRole("owner");
  const sp = await searchParams, sb = await createClient();
  const [{ data: locks }, partners] = await Promise.all([sb.from("period_locks").select("period").order("period", { ascending: false }).limit(36), partnerOptions()]);
  const locked = (locks ?? []).map((l) => l.period as string), chosen = [sp.p ?? []].flat().filter((x) => locked.includes(x)).slice(0, 12), pct = Number(sp.pct), ref = Number(sp.ref || 0);
  const ask = chosen.length > 0 && Boolean(sp.pct), ok = Number.isFinite(pct) && pct >= 0 && pct <= 100 && Number.isFinite(ref) && ref >= 0 && ref <= 100;
  const steps = [{ seq: 1, payee_kind: "iso", basis: "original", pct }, ...(ref ? [{ seq: 2, payee_kind: "referral", basis: "remaining", pct: ref }] : [])];
  const { data, error } = ask && ok ? await sb.rpc("replay_terms", { p_periods: chosen, p_steps: steps, p_iso_partner_id: sp.iso || null }) : { data: null, error: null };
  const rows = (data ?? []) as Row[], t = (k: keyof Row, l = rows) => l.reduce((a, r) => a + Number(r[k]), 0);
  return (
    <>
      <PageHeader title="Replay terms" description="See what closed months would have looked like with other partner terms. It only reads: no statement, payment or rule changes." />
      <Card><form className="space-y-4"><fieldset><legend className="mb-2 text-sm font-medium">Closed months</legend><div className="flex flex-wrap gap-3">{locked.map((m) => <label key={m} className="flex items-center gap-1.5 text-sm"><input type="checkbox" name="p" value={m} defaultChecked={chosen.length ? chosen.includes(m) : locked.indexOf(m) < 3} />{periodLabel(m)}</label>)}{!locked.length && <span className="text-sm text-slate-500">No month is closed yet.</span>}</div></fieldset>
        <div className="grid gap-3 sm:grid-cols-4"><Field label="ISO share %" name="pct" inputMode="decimal" defaultValue={sp.pct ?? "40"} required /><Field label="Referral % of what is left" name="ref" inputMode="decimal" defaultValue={sp.ref ?? "0"} /><Field label="Partner"><Select name="iso" options={partners.iso} empty="Every partner" defaultValue={sp.iso ?? ""} /></Field><div className="self-end"><button className={button("primary")}>Replay</button></div></div></form></Card>
      {ask && !ok && <div className="mt-4"><Alert tone="red">Enter percentages between 0 and 100.</Alert></div>}{error && <div className="mt-4"><Alert tone="red">{error.message}</Alert></div>}
      {ask && ok && !error && <><div className="mt-6 grid gap-4 sm:grid-cols-3"><Stat label="Company kept" value={money(t("actual_retained"))} /><Stat label="With these terms" value={money(t("replay_retained"))} /><Stat accent label="Difference" value={money(t("difference"))} /></div>
        <Card className="mt-6" title="By month" padded={false}><DataTable head={["Month", ">Partner shares then", ">With these terms", ">Company difference"]} empty="No lines" rows={chosen.map((m) => { const l = rows.filter((r) => r.period === m); return [periodLabel(m), money(t("actual_shares", l)), money(t("replay_shares", l)), money(t("difference", l))]; })} /></Card>
        <Card className="mt-6" title="By merchant" padded={false}><DataTable head={["Merchant", "Month", ">Residual", ">Kept then", ">Kept now", ">Difference"]} empty="No lines" rows={rows.slice(0, 300).map((r) => [<>{r.dba_name}<Muted>{r.mid} · {r.partner ?? "No partner"}</Muted></>, periodLabel(r.period), money(r.base), money(r.actual_retained), money(r.replay_retained), money(r.difference)])} />{rows.length > 300 && <p className="px-5 py-3 text-xs text-slate-500">Showing 300 of {rows.length}. The totals include all of them.</p>}</Card></>}
    </>
  );
}
