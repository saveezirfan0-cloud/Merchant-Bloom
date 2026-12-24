import { redirect } from "next/navigation";
import type { Metadata } from "next";
import { lineTypeLabel } from "@/lib/csv";
import { allRows } from "@/lib/pages";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, button, input, table } from "@/components/ui";
import { PrintButton } from "@/components/PrintButton";
import { cents, dateOnly, dateTime, money, pct, periodLabel, toPeriod } from "@/lib/format";
import type { Correction, IsoPartner, ResidualRow } from "@/lib/types";

export const metadata: Metadata = { title: "Partner statement" };

type Part = { source: "line" | "adjustment" | "items"; line_id: string | null; amount: number };
type Closed = { earnings: number; true_up: number; true_ups: { period: string; amount: number }[]; recovered: number; carried_out: number; payable: number };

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
  let parts: Part[] = [];
  let closed: Closed | null = null;
  if (period && partner) {
    const [{ data, error: loadError }, { data: lock }, { data: own, error: partError }, { data: statement }] = await Promise.all([
      allRows<ResidualRow>((a, b) => supabase.from("residuals_view").select("*").eq("period", period).eq("iso_partner_id", partner.id).order("dba_name").order("id").range(a, b)),
      s.isStaff ? supabase.from("period_locks").select("period").eq("period", period).maybeSingle() : Promise.resolve({ data: null }),
      allRows<Part>((a, b) => supabase.rpc("payee_statement", { p_kind: "iso", p_payee_id: partner.id, p_period: period }).order("source").order("line_id").range(a, b)),
      supabase.from("payee_periods").select("earnings, true_up, true_ups, recovered, carried_out, payable").eq("payee_kind", "iso").eq("payee_id", partner.id).eq("period", period).maybeSingle<Closed>(),
    ]);
    if (loadError || partError) throw new Error(loadError ?? partError ?? ""); // never show a partial payable total
    parts = own;
    closed = statement;
    // Held and unpublished lines are not on the statement, and neither are they here.
    const share = new Map(parts.filter((p) => p.source === "line").map((p) => [p.line_id, Number(p.amount)]));
    rows = data.filter((r) => share.has(r.id)).map((r) => ({ ...r, iso_payout: share.get(r.id)! }));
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
  const total = (list: Part[]) => list.reduce((a, p) => a + Number(p.amount), 0);
  const shown = new Set(rows.map((r) => r.id));
  const extra: [string, number][] = ([
    ["Shares of other accounts", total(parts.filter((p) => p.source === "line" && !shown.has(p.line_id!)))],
    ["Approved changes to earlier months", total(parts.filter((p) => p.source === "adjustment"))],
    ["Per-item payments", total(parts.filter((p) => p.source === "items"))],
  ] as [string, number][]).filter(([, v]) => cents(v) !== 0);
  const earned = cents(total(parts));
  // What was corrected after the month was closed. Without this line the rows would not add up to the payable amount.
  const lateChange = closed && (s.isIso || s.isPrivateOwner) ? cents(Number(closed.earnings) - earned) : 0;
  const byRule = (r: ResidualRow) => cents(Number(r.current_amount) * Number(r.split_pct ?? 0) / 100) !== cents(Number(r.iso_payout));
  const csvQs = new URLSearchParams({ ...(period ? { period: period.slice(0, 7) } : {}), ...(partner && s.isStaff ? { iso: partner.id } : {}) }).toString();

  return (
    <>
      <div className="print:hidden">
        <PageHeader title="Partner statement"
          description={s.isIso ? "Your monthly statement. Print it or save it as a PDF from the print dialog." : "A monthly statement per ISO partner, ready to print or save as PDF and send."}
          actions={<>
            {(s.isOwner || s.isIso) && <a href={`/api/export/residuals?${csvQs}`} className={button("secondary")}>CSV</a>}
            {parts.length > 0 && <PrintButton />}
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
            <div><dt className="text-xs uppercase tracking-wide text-slate-500">Lines</dt><dd className="mt-1 text-xl font-semibold">{rows.length}</dd></div>
            <div><dt className="text-xs uppercase tracking-wide text-slate-500">Processing volume</dt><dd className="mt-1 text-xl font-semibold">{money(sum("volume"))}</dd></div>
            <div><dt className="text-xs uppercase tracking-wide text-slate-500">Merchant residuals</dt><dd className="mt-1 text-xl font-semibold">{money(sum("current_amount"))}</dd></div>
            <div><dt className="text-xs uppercase tracking-wide text-slate-500">Earned this month</dt><dd className="mt-1 text-xl font-semibold text-emerald-700">{money(earned)}</dd></div>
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
                    <td className={table.tdRight}>{byRule(r) ? "by rule" : pct(r.split_pct)}</td>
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

          {(extra.length > 0 || closed) && (
            <dl className="mt-6 ml-auto max-w-sm space-y-1 text-sm break-inside-avoid">
              {([["Lines above", sum("iso_payout")], ...extra, ["Earned this month", earned],
                ...(closed ? [...(lateChange ? [["Changed after closing, goes on a later statement", lateChange]] : []), ...closed.true_ups.map((t) => [`Change to ${periodLabel(t.period)}`, Number(t.amount)]), ...(Number(closed.recovered) ? [["Earlier loss recovered", -Number(closed.recovered)]] : [])] : [])] as [string, number][])
                .map(([l, v]) => <div key={l} className="flex justify-between gap-6 text-slate-600"><dt>{l}</dt><dd className="tabular-nums">{money(v)}</dd></div>)}
              {closed && <div className="flex justify-between gap-6 border-t border-slate-200 pt-1 font-semibold text-slate-900"><dt>Payable</dt><dd className="tabular-nums">{money(closed.payable)}</dd></div>}
              {closed && Number(closed.carried_out) > 0 && <div className="flex justify-between gap-6 text-slate-600"><dt>Loss still to recover</dt><dd className="tabular-nums">{money(closed.carried_out)}</dd></div>}
            </dl>
          )}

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
            Payout = residual × split, or the agreed split rule. Figures are after corrections; held lines and voided imports are not included.
            {s.isStaff && !s.isPrivateOwner && " Private items are not included here; the partner's own statement has everything."}
            {s.modules && !s.modules.includes("money") && " Per-item payments and the closed statement are not shown to you."} Questions: contact Merchant Bloom.
          </footer>
        </article>
      )}
    </>
  );
}
