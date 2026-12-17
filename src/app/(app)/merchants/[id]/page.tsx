import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { getSession } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, TextLink, button, statusTone, table } from "@/components/ui";
import { dateOnly, money, pct, periodLabel } from "@/lib/format";
import type { IsoPartner, Merchant, ResidualRow } from "@/lib/types";

export const metadata: Metadata = { title: "Merchant" };

export default async function MerchantDetail({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const s = await getSession();
  const supabase = await createClient();

  // RLS: an ISO partner opening another partner's merchant gets no row -> 404.
  const { data: merchant } = await supabase.from("merchants").select("*").eq("id", id).maybeSingle<Merchant>();
  if (!merchant) notFound();

  const [{ data: partner }, { data: linesRaw }, { data: note }] = await Promise.all([
    merchant.iso_partner_id
      ? supabase.from("iso_partners").select("*").eq("id", merchant.iso_partner_id).maybeSingle<IsoPartner>()
      : Promise.resolve({ data: null }),
    supabase.from("residuals_view").select("*").eq("merchant_id", id).order("period", { ascending: false }),
    // Staff-only table: RLS returns nothing for ISO users.
    s.isStaff
      ? supabase.from("merchant_notes").select("notes").eq("merchant_id", id).maybeSingle<{ notes: string }>()
      : Promise.resolve({ data: null }),
  ]);
  const lines = (linesRaw ?? []) as ResidualRow[];
  const total = lines.reduce((a, l) => a + Number(l.current_amount), 0);
  const payout = lines.reduce((a, l) => a + Number(l.iso_payout), 0);
  const split = merchant.split_pct_override ?? partner?.default_split_pct ?? null;

  const info: [string, React.ReactNode][] = [
    ["MID", <span key="mid" className="font-mono">{merchant.mid}</span>],
    ["Legal name", merchant.legal_name ?? "—"],
    ["Processor", merchant.processor ?? "—"],
    ["ISO partner", partner ? partner.name : <Badge key="u" tone="amber">Unassigned</Badge>],
    ["Current split", split !== null ? `${pct(split)}${merchant.split_pct_override !== null ? " (merchant override)" : " (partner default)"}` : "—"],
    ["Opened", dateOnly(merchant.opened_on)],
    ["Contact", merchant.contact_name ?? "—"],
    ["Email", merchant.contact_email ?? "—"],
    ["Phone", merchant.contact_phone ?? "—"],
    ["Location", merchant.city ? `${merchant.city}, ${merchant.state ?? ""}` : "—"],
  ];

  return (
    <>
      <PageHeader eyebrow={<TextLink href="/merchants">← Merchants</TextLink>}
        title={merchant.dba_name}
        description={<span className="flex items-center gap-2"><Badge tone={statusTone(merchant.status)}>{merchant.status}</Badge> MID {merchant.mid}</span>}
        actions={s.isStaff ? <Link href={`/merchants/${id}/edit`} className={button("secondary")}>Edit merchant</Link> : undefined} />

      <div className="grid gap-6 lg:grid-cols-3">
        <Card title="Details" className="lg:col-span-1">
          <dl className="space-y-3 text-sm">
            {info.map(([k, v]) => (
              <div key={k} className="flex justify-between gap-4">
                <dt className="text-slate-500">{k}</dt><dd className="text-right font-medium text-slate-900">{v}</dd>
              </div>
            ))}
          </dl>
          {s.isStaff && note?.notes && (
            <div className="mt-4 rounded-lg bg-slate-50 p-3 text-sm text-slate-600">
              <div className="mb-1 text-xs font-semibold uppercase tracking-wide text-slate-400">Internal notes · staff only</div>
              <p className="whitespace-pre-wrap">{note.notes}</p>
            </div>
          )}
        </Card>

        <Card title="Residual history" className="lg:col-span-2" padded={false}
          description={`${lines.length} month(s) · ${money(total)} total residual · ${money(payout)} ISO payout`}>
          {lines.length ? (
            <div className={table.wrap}>
              <table className={table.table + " w-full"}>
                <thead><tr>
                  <th className={table.th}>Month</th><th className={table.th}>Processor</th>
                  <th className={table.thRight}>Volume</th><th className={table.thRight}>Original</th>
                  <th className={table.thRight}>Current</th><th className={table.thRight}>Split</th><th className={table.thRight}>ISO payout</th>
                </tr></thead>
                <tbody>
                  {lines.map((l) => (
                    <tr key={l.id} className={table.row}>
                      <td className={table.td}><TextLink href={`/residuals/${l.id}`}>{periodLabel(l.period)}</TextLink></td>
                      <td className={table.td}>{l.processor}</td>
                      <td className={table.tdRight}>{money(l.volume)}</td>
                      <td className={table.tdRight + (l.correction_count ? " text-slate-400 line-through decoration-slate-300" : "")}>{money(l.original_amount)}</td>
                      <td className={table.tdRight + " font-medium text-slate-900"}>{money(l.current_amount)}{l.correction_count > 0 && <Badge tone="amber" className="ml-2">{l.correction_count} corr.</Badge>}</td>
                      <td className={table.tdRight}>{pct(l.split_pct)}</td>
                      <td className={table.tdRight}>{money(l.iso_payout)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ) : <EmptyState title="No residuals imported for this merchant yet" />}
        </Card>
      </div>
    </>
  );
}
