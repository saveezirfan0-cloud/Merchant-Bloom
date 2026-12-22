import { redirect } from "next/navigation";
import type { Metadata } from "next";
import Link from "next/link";
import { getSession, homeFor } from "@/lib/auth";
import { mayOpen } from "@/lib/page-modules";
import { createClient } from "@/lib/supabase/server";
import { Alert, Badge, Card, EmptyState, PageHeader, Stat, TextLink, button, table } from "@/components/ui";
import { BarChart } from "@/components/BarChart";
import { count, dateTime, money, moneyShort, periodLabel } from "@/lib/format";
import { accountsFor } from "@/lib/people";
import { today } from "@/lib/time";
import { importColumns, type ResidualImport, type ResidualRow } from "@/lib/types";

export const metadata: Metadata = { title: "Dashboard" };

type Summary = {
  period: string; iso_partner_id: string | null; iso_partner_name: string | null; merchant_count: number;
  volume: number; original_total: number; current_total: number; iso_payout_total: number; house_net_total: number; correction_count: number;
};

export default async function Dashboard({ searchParams }: { searchParams: Promise<{ error?: string }> }) {
  const { error } = await searchParams;
  const s = await getSession();
  if (homeFor(s.role) !== "/dashboard") redirect(homeFor(s.role));
  if (!mayOpen("/dashboard", s.modules)) redirect(error ? `/my-day?error=${encodeURIComponent(error)}` : "/my-day");
  const supabase = await createClient();

  const [{ data: summaryRaw }, { count: merchantCount }, { count: activeCount }] = await Promise.all([
    supabase.from("period_summary").select("*").order("period"),
    supabase.from(accountsFor(s.role)).select("id", { count: "exact", head: true }),
    supabase.from(accountsFor(s.role)).select("id", { count: "exact", head: true }).eq("status", "active"),
  ]);
  const summary = (summaryRaw ?? []) as Summary[];

  // Roll up by period
  const byPeriod = new Map<string, { current: number; payout: number; house: number; original: number; corrections: number; volume: number }>();
  for (const r of summary) {
    const p = byPeriod.get(r.period) ?? { current: 0, payout: 0, house: 0, original: 0, corrections: 0, volume: 0 };
    p.current += Number(r.current_total); p.payout += Number(r.iso_payout_total); p.house += Number(r.house_net_total);
    p.original += Number(r.original_total); p.corrections += r.correction_count; p.volume += Number(r.volume);
    byPeriod.set(r.period, p);
  }
  const periods = [...byPeriod.keys()].sort();
  const latest = periods.at(-1);
  const prev = periods.at(-2);
  const L = latest ? byPeriod.get(latest)! : null;
  const P = prev ? byPeriod.get(prev)! : null;
  const headline = s.isIso ? L?.payout : L?.current;
  const prevHeadline = s.isIso ? P?.payout : P?.current;
  const change = headline !== undefined && prevHeadline ? ((headline - prevHeadline) / prevHeadline) * 100 : null;

  const chart = periods.slice(-12).map((p) => {
    const v = byPeriod.get(p)!;
    return s.isIso ? { period: p, value: v.payout } : { period: p, value: v.current, secondary: v.payout };
  });

  const [{ data: topRaw }, importsRes] = await Promise.all([
    latest
      ? supabase.from("residuals_view").select("*").eq("period", latest).order("current_amount", { ascending: false }).limit(8)
      : Promise.resolve({ data: [] as ResidualRow[] }),
    s.isStaff
      ? supabase.from("residual_imports").select(importColumns).order("created_at", { ascending: false }).limit(5)
      : Promise.resolve({ data: [] as ResidualImport[] }),
  ]);
  type Sum = Record<"expected" | "collected" | "earned" | "held" | "approved" | "paid" | "awaiting_bank" | "reversed", number | null>;
  const { data: sumRaw } = latest && mayOpen("/money", s.modules) ? await supabase.rpc("money_summary", { p_from: periods.at(-3) ?? latest, p_to: today() }) : { data: null };
  const m = sumRaw as (Sum & { excludes_private: boolean }) | null;
  const flow: [string, number | null | undefined, string][] = s.isIso
    ? [["Earned", m?.earned, "Your share"], ["Approved", m?.approved, "Ready to pay"], ["Sent, not confirmed", m?.awaiting_bank, "Waiting for the bank"], ["Paid", m?.paid, "Confirmed by the bank"], ["Returned", m?.reversed, "The bank sent it back"]]
    : [["Expected", m?.expected, "From statements"], ["Collected", m?.collected, "In the bank"], ["Held", m?.held, "Waiting for a decision"], ["Earned by partners", m?.earned, "Their share"], ["Approved", m?.approved, "Ready to pay"], ["Sent, not confirmed", m?.awaiting_bank, "Waiting for the bank"], ["Paid", m?.paid, "Confirmed by the bank"], ["Returned", m?.reversed, "The bank sent it back"]];
  const top = (topRaw ?? []) as ResidualRow[];
  const imports = (importsRes.data ?? []) as ResidualImport[];
  const partnerRows = latest ? summary.filter((r) => r.period === latest).sort((a, b) => Number(b.current_total) - Number(a.current_total)) : [];

  return (
    <>
      <PageHeader
        title={s.isIso ? `Welcome, ${s.partner?.name ?? "partner"}` : "Dashboard"}
        description={s.isIso
          ? "Your merchants and residual payouts. This portal is read-only; contact Merchant Bloom staff to request changes."
          : "Portfolio-wide residuals across all ISO partners."}
        actions={s.isStaff ? (
          <>
            <Link href="/imports" className={button("primary")}>Import residuals</Link>
            <Link href="/residuals" className={button("secondary")}>View residuals</Link>
          </>
        ) : <Link href="/residuals" className={button("primary")}>View my residuals</Link>}
      />
      {error === "forbidden" && <div className="mb-6"><Alert tone="amber" title="Not available for your role">That page is restricted. You&apos;ve been returned to the dashboard.</Alert></div>}

      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <Stat accent label={s.isIso ? `Your payout · ${periodLabel(latest)}` : `Gross residuals · ${periodLabel(latest)}`}
          value={money(headline ?? 0)}
          hint={change !== null ? <span className={change >= 0 ? "text-emerald-700" : "text-rose-700"}>{change >= 0 ? "▲" : "▼"} {Math.abs(change).toFixed(1)}% vs {periodLabel(prev)}</span> : "—"} />
        {s.isIso
          ? <Stat label={`Merchant residuals · ${periodLabel(latest)}`} value={money(L?.current ?? 0)} hint={`Your split: ${s.partner?.default_split_pct ?? "—"}% default`} />
          : <Stat label={`ISO payouts · ${periodLabel(latest)}`} value={money(L?.payout ?? 0)} hint={`House net ${money(L?.house ?? 0)}`} />}
        <Stat label={s.isIso ? "Your merchants" : "Merchants"} value={count(merchantCount ?? 0)} hint={`${count(activeCount ?? 0)} active`} />
        <Stat label={`Processing volume · ${periodLabel(latest)}`} value={moneyShort(L?.volume ?? 0)} hint={`${count(L?.corrections ?? 0)} corrected line(s)`} />
      </div>

      {m && <Card title={`Where the money is · since ${periodLabel(periods.at(-3) ?? latest)}`} className="mt-6">
        <dl className="grid grid-cols-2 gap-x-6 gap-y-4 sm:grid-cols-4">{flow.map(([l, v, h]) => <div key={l}><dt className="text-xs font-medium text-slate-500">{l}</dt><dd className="mt-0.5 text-lg font-semibold tabular-nums text-slate-900">{money(v ?? 0)}</dd><dd className="text-xs text-slate-500">{h}</dd></div>)}</dl>
        {m.excludes_private && <p className="mt-4 text-xs text-slate-500">Private items are not included.</p>}
      </Card>}

      <div className="mt-6 grid gap-6 lg:grid-cols-5">
        <Card className="lg:col-span-3" title={s.isIso ? "Your payouts by month" : "Residuals by month"}
          description={s.isIso ? "After corrections, at your split %." : "Gross residuals after corrections; dark segment = ISO payouts."}>
          {chart.length ? <BarChart data={chart} primaryLabel={s.isIso ? "Your payout" : "Gross residual"} secondaryLabel={s.isIso ? undefined : "ISO payouts"} />
            : <EmptyState title="No residuals yet">{s.isStaff ? "Import a processor CSV to get started." : "Nothing has been reported for your merchants yet."}</EmptyState>}
        </Card>

        {s.isStaff ? (
          <Card className="lg:col-span-2" title={`By ISO partner · ${periodLabel(latest)}`} padded={false}>
            {partnerRows.length ? (
              <div className={table.wrap}><table className={table.table + " w-full"}>
                <thead><tr><th className={table.th}>Partner</th><th className={table.thRight}>Gross</th><th className={table.thRight}>Payout</th></tr></thead>
                <tbody>
                  {partnerRows.map((r) => (
                    <tr key={r.iso_partner_id ?? "none"}>
                      <td className={table.td + " whitespace-normal"}>{r.iso_partner_name ?? <Badge tone="amber">Unassigned</Badge>}<div className="text-xs text-slate-400">{r.merchant_count} merchants</div></td>
                      <td className={table.tdRight}>{money(r.current_total)}</td>
                      <td className={table.tdRight}>{money(r.iso_payout_total)}</td>
                    </tr>
                  ))}
                </tbody>
              </table></div>
            ) : <EmptyState title="No data" />}
          </Card>
        ) : (
          <Card className="lg:col-span-2" title="Your access">
            <ul className="space-y-3 text-sm text-slate-600">
              <li className="flex gap-2"><span className="text-emerald-600">✓</span> Only merchants assigned to <b className="font-medium text-slate-900">{s.partner?.name}</b> are visible to you.</li>
              <li className="flex gap-2"><span className="text-emerald-600">✓</span> Every residual shows the original amount and any corrections, with reasons.</li>
              <li className="flex gap-2"><span className="text-emerald-600">✓</span> Download your own statement (CSV or PDF) at any time.</li>
              <li className="flex gap-2"><span className="text-slate-400">✕</span> Editing is disabled for partner accounts.</li>
            </ul>
          </Card>
        )}
      </div>

      <div className="mt-6 grid gap-6 lg:grid-cols-2">
        <Card title={`Top merchants · ${periodLabel(latest)}`} padded={false} action={<TextLink href="/residuals" className="text-xs">All residuals →</TextLink>}>
          {top.length ? (
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>Merchant</th><th className={table.thRight}>Residual</th><th className={table.thRight}>{s.isIso ? "Your payout" : "ISO payout"}</th></tr></thead>
              <tbody>
                {top.map((r) => (
                  <tr key={r.id} className={table.row}>
                    <td className={table.td}><TextLink href={`/merchants/${r.merchant_id}`}>{r.dba_name}</TextLink><div className="text-xs text-slate-400">MID {r.mid}</div></td>
                    <td className={table.tdRight}>{money(r.current_amount)}{r.correction_count > 0 && <Badge tone="amber" className="ml-2">corrected</Badge>}</td>
                    <td className={table.tdRight}>{money(r.iso_payout)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          ) : <EmptyState title="No residuals for this period" />}
        </Card>

        {s.isStaff && (
          <Card title="Recent imports" padded={false} action={<TextLink href="/imports" className="text-xs">All imports →</TextLink>}>
            {imports.length ? (
              <ul className="divide-y divide-slate-100">
                {imports.map((i) => (
                  <li key={i.id} className="flex items-center justify-between gap-4 px-5 py-3 text-sm">
                    <div className="min-w-0">
                      <TextLink href={`/imports/${i.id}`} className="block truncate">{i.file_name}</TextLink>
                      <div className="text-xs text-slate-400">{i.processor} · {periodLabel(i.period)} · {dateTime(i.created_at)}</div>
                    </div>
                    <div className="flex shrink-0 gap-1">
                      {i.voided_at && <Badge tone="red">voided</Badge>}
                      <Badge tone="green">{i.inserted_rows} added</Badge>
                      {i.duplicate_rows > 0 && <Badge tone="amber">{i.duplicate_rows} dup</Badge>}
                      {i.error_rows > 0 && <Badge tone="red">{i.error_rows} err</Badge>}
                    </div>
                  </li>
                ))}
              </ul>
            ) : <EmptyState title="No imports yet" />}
          </Card>
        )}
      </div>
    </>
  );
}
