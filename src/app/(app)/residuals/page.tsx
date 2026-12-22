import { redirect } from "next/navigation";
import type { Metadata } from "next";
import { lineTypeLabel } from "@/lib/csv";
import Link from "next/link";
import { allRows } from "@/lib/pages";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, TextLink, button, input, table } from "@/components/ui";
import { money, pct, periodLabel, toPeriod } from "@/lib/format";
import type { IsoPartner, ResidualRow } from "@/lib/types";

export const metadata: Metadata = { title: "Residuals" };
const PAGE_SIZE = 100;

export default async function ResidualsPage({ searchParams }: { searchParams: Promise<{ period?: string; iso?: string; q?: string; corrected?: string; page?: string }> }) {
  const sp = await searchParams;
  const s = await requireRole("owner", "staff", "iso");
  if (s.isReferral) redirect("/referrals");
  const supabase = await createClient();

  const [{ data: summary }, { data: partnersRaw }] = await Promise.all([
    supabase.from("period_summary").select("period"),
    s.isStaff ? supabase.from("iso_partners").select("*").order("name") : Promise.resolve({ data: [] }),
  ]);
  const periods = [...new Set((summary ?? []).map((r: { period: string }) => r.period))].sort().reverse();
  const period = toPeriod(sp.period) ?? periods[0] ?? null;
  const partners = (partnersRaw ?? []) as IsoPartner[];
  const q = (sp.q ?? "").replace(/[%,()*\\]/g, " ").trim();

  let rows: ResidualRow[] = [];
  if (period) {
    rows = (await allRows<ResidualRow>((a, b) => {
      let query = supabase.from("residuals_view").select("*").eq("period", period).order("dba_name").order("id").range(a, b);
      if (s.isStaff && sp.iso === "none") query = query.is("iso_partner_id", null);
      else if (s.isStaff && sp.iso) query = query.eq("iso_partner_id", sp.iso);
      if (q) query = query.or(`dba_name.ilike.%${q}%,mid.ilike.%${q}%`);
      if (sp.corrected === "1") query = query.gt("correction_count", 0);
      return query;
    })).data;
  }
  const sum = (k: keyof ResidualRow) => rows.reduce((a, r) => a + Number(r[k] ?? 0), 0);
  // Totals cover every matching line; the table shows one page at a time.
  const pages = Math.max(1, Math.ceil(rows.length / PAGE_SIZE));
  const page = Math.min(pages, Math.max(1, Number(sp.page) || 1));
  const shown = rows.slice((page - 1) * PAGE_SIZE, page * PAGE_SIZE);
  const pageQs = (p: number) => new URLSearchParams({
    ...(period ? { period: period.slice(0, 7) } : {}), ...(sp.iso ? { iso: sp.iso } : {}), ...(sp.q ? { q: sp.q } : {}),
    ...(sp.corrected ? { corrected: sp.corrected } : {}), page: String(p),
  }).toString();
  const exportQs = new URLSearchParams({ ...(period ? { period: period.slice(0, 7) } : {}), ...(sp.iso ? { iso: sp.iso } : {}) }).toString();

  return (
    <>
      <PageHeader title="Residuals"
        description={s.isIso
          ? "Your monthly residual statement. Corrected lines show the original imported amount alongside the corrected amount."
          : "Monthly residuals by merchant. Original amounts are never overwritten — click a line to see or add corrections."}
        actions={<>
          <Link href={`/statements?${exportQs}`} className={button("secondary")}>Statement</Link>
          {s.isStaff && !s.isOwner && <a href="/exports" className={button("secondary")}>Ask for an export</a>}
          {(s.isOwner || s.isIso) && <a href={`/api/export/residuals?${exportQs}`} className={button("secondary")}>Export CSV</a>}
        </>} />

      <Card padded={false}>
        <form className="flex flex-wrap items-end gap-3 border-b border-slate-100 p-4">
          <select name="period" defaultValue={period?.slice(0, 7) ?? ""} className={input + " max-w-[160px]"} aria-label="Month">
            {periods.map((p) => <option key={p} value={p.slice(0, 7)}>{periodLabel(p)}</option>)}
          </select>
          {s.isStaff && (
            <select name="iso" defaultValue={sp.iso ?? ""} className={input + " max-w-[220px]"} aria-label="ISO partner">
              <option value="">All ISO partners</option>
              <option value="none">Unassigned</option>
              {partners.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          )}
          <input name="q" defaultValue={sp.q} placeholder="Search name or MID…" className={input + " max-w-xs"} />
          <label className="flex items-center gap-2 text-sm text-slate-600">
            <input type="checkbox" name="corrected" value="1" defaultChecked={sp.corrected === "1"} className="rounded border-slate-300" /> Corrected only
          </label>
          <button className={button("secondary")}>Apply</button>
        </form>

        {rows.length ? (
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr>
                <th className={table.th}>Merchant</th>
                {s.isStaff && <th className={table.th}>ISO partner</th>}
                <th className={table.th}>Processor</th>
                <th className={table.thRight}>Volume</th>
                <th className={table.thRight}>Original</th>
                <th className={table.thRight}>Current</th>
                <th className={table.thRight}>Split</th>
                <th className={table.thRight}>{s.isIso ? "Your payout" : "ISO payout"}</th>
                {s.isStaff && <th className={table.thRight}>House net</th>}
              </tr></thead>
              <tbody>
                {shown.map((r) => (
                  <tr key={r.id} className={table.row}>
                    <td className={table.td}><TextLink href={`/residuals/${r.id}`}>{r.dba_name}</TextLink><div className="font-mono text-xs text-slate-400">{r.mid}{r.line_type !== "residual" && <span className="ml-2 font-sans text-slate-500">· {lineTypeLabel(r.line_type)}</span>}</div></td>
                    {s.isStaff && <td className={table.td}>{r.iso_partner_name ?? <Badge tone="amber">Unassigned</Badge>}</td>}
                    <td className={table.td}>{r.processor}</td>
                    <td className={table.tdRight}>{money(r.volume)}</td>
                    <td className={table.tdRight + (r.correction_count ? " text-slate-400 line-through decoration-slate-300" : "")}>{money(r.original_amount)}</td>
                    <td className={table.tdRight + " font-medium text-slate-900"}>
                      {r.correction_count > 0 && <Badge tone="amber" className="mr-2">corrected</Badge>}{money(r.current_amount)}
                    </td>
                    <td className={table.tdRight}>{pct(r.split_pct)}</td>
                    <td className={table.tdRight}>{money(r.iso_payout)}</td>
                    {s.isStaff && <td className={table.tdRight}>{money(r.house_net)}</td>}
                  </tr>
                ))}
              </tbody>
              <tfoot>
                <tr className="bg-slate-50 font-semibold text-slate-900">
                  <td className={table.td} colSpan={s.isStaff ? 3 : 2}>Total · {rows.length} line(s){pages > 1 ? " (all pages)" : ""}</td>
                  <td className={table.tdRight}>{money(sum("volume"))}</td>
                  <td className={table.tdRight}>{money(sum("original_amount"))}</td>
                  <td className={table.tdRight}>{money(sum("current_amount"))}</td>
                  <td className={table.tdRight}></td>
                  <td className={table.tdRight}>{money(sum("iso_payout"))}</td>
                  {s.isStaff && <td className={table.tdRight}>{money(sum("house_net"))}</td>}
                </tr>
              </tfoot>
            </table>
          </div>
        ) : <EmptyState title="No residuals for this selection" />}
        {pages > 1 && (
          <div className="flex items-center justify-between border-t border-slate-100 px-4 py-3 text-sm">
            <span className="text-slate-500">Page {page} of {pages} · showing {shown.length} of {rows.length}</span>
            <div className="flex gap-2">
              {page > 1 && <Link className={button("secondary")} href={`?${pageQs(page - 1)}`}>Previous</Link>}
              {page < pages && <Link className={button("secondary")} href={`?${pageQs(page + 1)}`}>Next</Link>}
            </div>
          </div>
        )}
      </Card>
    </>
  );
}
