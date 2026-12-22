import { redirect } from "next/navigation";
import type { Metadata } from "next";
import { lineTypeLabel } from "@/lib/csv";
import { allRows } from "@/lib/pages";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, button, input, table } from "@/components/ui";
import { PrintButton } from "@/components/PrintButton";
import { dateOnly, dateTime, money, pct, periodLabel, toPeriod } from "@/lib/format";
import type { Correction, IsoPartner, ResidualRow } from "@/lib/types";

export const metadata: Metadata = { title: "Partner statement" };

export default async function StatementPage({ searchParams }: { searchParams: Promise<{ period?: string; iso?: string }> }) {
  const sp = await searchParams;
  const s = await requireRole("owner", "staff", "iso");
  if (s.isReferral) redirect("/referrals");
  const supabase = await createClient();

  const [{ data: summary }, { data: partnersRaw }] = await Promise.all([
    supabase.from("period_summary").select("period"),
    s.isStaff ? supabase.from("iso_partners").select("*").order("name") : Promise.resolve({ data: s.partner ? [s.partner] : [] }),
  ]);
  const periods = [...new Set((summary ?? []).map((r: { period: string }) => r.period))].sort().reverse();
  const period = toPeriod(sp.period) ?? periods[0] ?? null;
  const partners = (partnersRaw ?? []) as IsoPartner[];
  // ISO users always get their own partner, whatever the URL says; RLS enforces the same.
  const partner = s.isIso ? s.partner : partners.find((p) => p.id === sp.iso) ?? partners[0] ?? null;

  let rows: ResidualRow[] = [];
  let corrections: (Correction & { dba_name: string; mid: string })[] = [];
  let locked = false;
  if (period && partner) {
    const [{ data, error: loadError }, { data: lock }] = await Promise.all([
      allRows<ResidualRow>((a, b) => supabase.from("residuals_view").select("*").eq("period", period).eq("iso_partner_id", partner.id).order("dba_name").order("id").range(a, b)),
      s.isStaff ? supabase.from("period_locks").select("period").eq("period", period).maybeSingle() : Promise.resolve({ data: null }),
    ]);
    if (loadError) throw new Error(loadError); // never show a partial payable total
    rows = data;
    locked = Boolean(lock);
    const corrected = rows.filter((r) => r.correction_count > 0);
    if (corrected.length) {
      const { data: c } = await supabase.from("residual_corrections").select("*")
        .in("residual_line_id", corrected.map((r) => r.id)).order("id");
      const byId = new Map(corrected.map((r) => [r.id, r]));
      corrections = ((c ?? []) as Correction[]).map((x) => ({ ...x, dba_name: byId.get(x.residual_line_id)?.dba_name ?? "", mid: byId.get(x.residual_line_id)?.mid ?? "" }));
    }
  }
  const sum = (k: keyof ResidualRow) => rows.reduce((a, r) => a + Number(r[k] ?? 0), 0);
  const csvQs = new URLSearchParams({ ...(period ? { period: period.slice(0, 7) } : {}), ...(partner && s.isStaff ? { iso: partner.id } : {}) }).toString();

  return (
    <>
      <div className="print:hidden">
        <PageHeader title="Partner statement"
          description={s.isIso ? "Your monthly statement. Print it or save it as a PDF from the print dialog." : "A monthly statement per ISO partner, ready to print or save as PDF and send."}
          actions={<>
            {(s.isOwner || s.isIso) && <a href={`/api/export/residuals?${csvQs}`} className={button("secondary")}>CSV</a>}
            {rows.length > 0 && <PrintButton />}
          </>} />
        <Card padded={false} className="mb-6">
          <form className="flex flex-wrap items-end gap-3 p-4">
            <select name="period" defaultValue={period?.slice(0, 7) ?? ""} className={input + " max-w-[160px]"} aria-label="Month">
              {periods.map((p) => <option key={p} value={p.slice(0, 7)}>{periodLabel(p)}</option>)}
            </select>
            {s.isStaff && (
              <select name="iso" defaultValue={partner?.id ?? ""} className={input + " max-w-[240px]"} aria-label="ISO partner">
                {partners.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            )}
            <button className={button("secondary")}>Show</button>
          </form>
        </Card>
      </div>

      {!partner || !period ? <Card><EmptyState title="Nothing to show yet">No residuals have been imported.</EmptyState></Card> : (
        <article className="rounded-xl border border-slate-200 bg-white p-8 shadow-sm print:border-0 print:p-0 print:shadow-none">
          <header className="flex flex-wrap items-start justify-between gap-6 border-b border-slate-200 pb-6">
            <div>
              <div className="text-xs font-semibold uppercase tracking-wider text-emerald-700">Merchant Bloom · Residual statement</div>
              <h2 className="mt-1 text-2xl font-semibold text-slate-900">{partner.name}</h2>
              <div className="mt-1 text-sm text-slate-500">Partner code {partner.code}{partner.contact_name ? ` · ${partner.contact_name}` : ""}</div>
            </div>
            <div className="text-right text-sm text-slate-600">
              <div className="text-lg font-semibold text-slate-900">{periodLabel(period)}</div>
              <div>Generated {dateOnly(new Date().toISOString())}</div>
              {s.isStaff && <div className="mt-1">{locked ? <Badge tone="blue">Month closed</Badge> : <Badge tone="amber">Month open, figures may change</Badge>}</div>}
            </div>
          </header>

          <dl className="grid grid-cols-2 gap-4 py-6 sm:grid-cols-4">
            <div><dt className="text-xs uppercase tracking-wide text-slate-500">Merchants</dt><dd className="mt-1 text-xl font-semibold">{rows.length}</dd></div>
            <div><dt className="text-xs uppercase tracking-wide text-slate-500">Processing volume</dt><dd className="mt-1 text-xl font-semibold">{money(sum("volume"))}</dd></div>
            <div><dt className="text-xs uppercase tracking-wide text-slate-500">Merchant residuals</dt><dd className="mt-1 text-xl font-semibold">{money(sum("current_amount"))}</dd></div>
            <div><dt className="text-xs uppercase tracking-wide text-slate-500">Payout to partner</dt><dd className="mt-1 text-xl font-semibold text-emerald-700">{money(sum("iso_payout"))}</dd></div>
          </dl>

          {rows.length ? (
            <div className={table.wrap}><table className={table.table + " w-full"}>
              <thead><tr>
                <th className={table.th}>Merchant</th><th className={table.th}>MID</th><th className={table.th}>Processor</th>
                <th className={table.thRight}>Volume</th><th className={table.thRight}>Residual</th><th className={table.thRight}>Split</th><th className={table.thRight}>Payout</th>
              </tr></thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.id} className="break-inside-avoid">
                    <td className={table.td + " whitespace-normal"}>{r.dba_name}{r.correction_count > 0 && <span className="ml-1 text-xs text-amber-700">*</span>}{r.line_type !== "residual" && <div className="text-xs text-slate-500">{lineTypeLabel(r.line_type)}</div>}</td>
                    <td className={table.td + " font-mono text-xs"}>{r.mid}</td>
                    <td className={table.td}>{r.processor}</td>
                    <td className={table.tdRight}>{money(r.volume)}</td>
                    <td className={table.tdRight}>{money(r.current_amount)}</td>
                    <td className={table.tdRight}>{pct(r.split_pct)}</td>
                    <td className={table.tdRight + " font-medium text-slate-900"}>{money(r.iso_payout)}</td>
                  </tr>
                ))}
              </tbody>
              <tfoot>
                <tr className="font-semibold text-slate-900">
                  <td className={table.td} colSpan={3}>Total</td>
                  <td className={table.tdRight}>{money(sum("volume"))}</td>
                  <td className={table.tdRight}>{money(sum("current_amount"))}</td>
                  <td className={table.tdRight}></td>
                  <td className={table.tdRight}>{money(sum("iso_payout"))}</td>
                </tr>
              </tfoot>
            </table></div>
          ) : <EmptyState title={`No residuals for ${partner.name} in ${periodLabel(period)}`} />}

          {corrections.length > 0 && (
            <section className="mt-8 break-inside-avoid">
              <h3 className="text-sm font-semibold text-slate-900">* Corrections this month</h3>
              <p className="text-xs text-slate-500">The amount the processor reported is kept; each correction is listed with its reason.</p>
              <div className={table.wrap + " mt-2"}><table className={table.table + " w-full"}>
                <thead><tr><th className={table.th}>Merchant</th><th className={table.thRight}>From</th><th className={table.thRight}>To</th><th className={table.th}>Reason</th><th className={table.th}>When</th></tr></thead>
                <tbody>
                  {corrections.map((c) => (
                    <tr key={c.id}>
                      <td className={table.td}>{c.dba_name}<div className="font-mono text-xs text-slate-500">{c.mid}</div></td>
                      <td className={table.tdRight}>{money(c.previous_amount)}</td>
                      <td className={table.tdRight}>{money(c.corrected_amount)}</td>
                      <td className={table.td + " whitespace-normal"}>{c.reason}</td>
                      <td className={table.td}>{dateTime(c.created_at)}</td>
                    </tr>
                  ))}
                </tbody>
              </table></div>
            </section>
          )}

          <footer className="mt-8 border-t border-slate-200 pt-4 text-xs text-slate-500">
            Payout = residual × split. Figures are after corrections; voided imports are excluded. Questions: contact Merchant Bloom.
          </footer>
        </article>
      )}
    </>
  );
}
