import { redirect } from "next/navigation";
import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, TextLink, button, input, statusTone, table } from "@/components/ui";
import { dateOnly, pct } from "@/lib/format";
import { accountsFor } from "@/lib/people";
import type { IsoPartner, Merchant } from "@/lib/types";

export const metadata: Metadata = { title: "Merchants" };
const PAGE_SIZE = 50;

export default async function MerchantsPage({ searchParams }: { searchParams: Promise<{ q?: string; iso?: string; status?: string; page?: string }> }) {
  const sp = await searchParams;
  const s = await requireRole("owner", "staff", "iso");
  if (s.isReferral) redirect("/referrals");
  const supabase = await createClient();
  const page = Math.max(1, Number(sp.page) || 1);
  const q = (sp.q ?? "").replace(/[%,()*\\]/g, " ").trim();

  const { data: partnersRaw } = await supabase.from("iso_partners").select("*").order("name");
  const partners = (partnersRaw ?? []) as IsoPartner[];
  const partnerById = new Map(partners.map((p) => [p.id, p]));

  let query = supabase.from(accountsFor(s.role)).select("*", { count: "exact" }).order("dba_name").range((page - 1) * PAGE_SIZE, page * PAGE_SIZE - 1);
  if (q) query = query.or(`dba_name.ilike.%${q}%,mid.ilike.%${q}%,legal_name.ilike.%${q}%`);
  if (s.isStaff && sp.iso === "none") query = query.is("iso_partner_id", null);
  else if (s.isStaff && sp.iso) query = query.eq("iso_partner_id", sp.iso);
  if (sp.status) query = query.eq("status", sp.status);
  const { data, count } = await query;
  const merchants = (data ?? []) as Merchant[];
  const pages = Math.max(1, Math.ceil((count ?? 0) / PAGE_SIZE));
  const qs = (p: number) => new URLSearchParams({ ...(sp.q ? { q: sp.q } : {}), ...(sp.iso ? { iso: sp.iso } : {}), ...(sp.status ? { status: sp.status } : {}), page: String(p) }).toString();

  return (
    <>
      <PageHeader title="Merchants"
        description={s.isIso ? `Merchants assigned to ${s.partner?.name}.` : "All merchants across ISO partners. Unassigned merchants are visible to staff only."}
        actions={<>
          {s.isStaff && !s.isOwner && <a href="/exports" className={button("secondary")}>Ask for an export</a>}
          {(s.isOwner || s.isIso) && <a href={`/api/export/merchants`} className={button("secondary")}>Export CSV</a>}
          {s.isStaff && <Link href="/merchants/new" className={button("primary")}>New merchant</Link>}
        </>} />

      <Card padded={false}>
        <form className="flex flex-wrap items-end gap-3 border-b border-slate-100 p-4">
          <input name="q" defaultValue={sp.q} placeholder="Search name or MID…" className={input + " max-w-xs"} />
          {s.isStaff && (
            <select name="iso" aria-label="ISO partner" defaultValue={sp.iso ?? ""} className={input + " max-w-[220px]"}>
              <option value="">All ISO partners</option>
              <option value="none">Unassigned</option>
              {partners.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          )}
          <select name="status" aria-label="Status" defaultValue={sp.status ?? ""} className={input + " max-w-[160px]"}>
            <option value="">Any status</option>
            {["active", "pending", "inactive", "closed"].map((x) => <option key={x} value={x}>{x[0].toUpperCase() + x.slice(1)}</option>)}
          </select>
          <button className={button("secondary")}>Filter</button>
          <span className="ml-auto text-xs text-slate-500">{count ?? 0} merchant{count === 1 ? "" : "s"}</span>
        </form>

        {merchants.length ? (
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr>
                <th className={table.th}>Merchant</th><th className={table.th}>MID</th>
                {s.isStaff && <th className={table.th}>ISO partner</th>}
                <th className={table.th}>Processor</th><th className={table.th}>Status</th>
                <th className={table.thRight}>Split</th><th className={table.th}>Opened</th>
              </tr></thead>
              <tbody>
                {merchants.map((m) => {
                  const partner = m.iso_partner_id ? partnerById.get(m.iso_partner_id) : null;
                  const split = m.split_pct_override ?? partner?.default_split_pct ?? null;
                  return (
                    <tr key={m.id} className={table.row}>
                      <td className={table.td}><TextLink href={`/merchants/${m.id}`}>{m.dba_name}</TextLink>{m.city && <div className="text-xs text-slate-500">{m.city}, {m.state}</div>}</td>
                      <td className={table.td + " font-mono text-xs"}>{m.mid}</td>
                      {s.isStaff && <td className={table.td}>{partner ? partner.name : <Badge tone="amber">Unassigned</Badge>}</td>}
                      <td className={table.td}>{m.processor ?? "—"}</td>
                      <td className={table.td}><Badge tone={statusTone(m.status)}>{m.status}</Badge></td>
                      <td className={table.tdRight}>{pct(split)}{m.split_pct_override !== null && <span className="ml-1 text-xs text-slate-500">(override)</span>}</td>
                      <td className={table.td}>{dateOnly(m.opened_on)}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        ) : <EmptyState title="No merchants found">Try a different search or filter.</EmptyState>}

        {pages > 1 && (
          <div className="flex items-center justify-between border-t border-slate-100 px-4 py-3 text-sm">
            <span className="text-slate-500">Page {page} of {pages}</span>
            <div className="flex gap-2">
              {page > 1 && <Link className={button("secondary")} href={`?${qs(page - 1)}`}>Previous</Link>}
              {page < pages && <Link className={button("secondary")} href={`?${qs(page + 1)}`}>Next</Link>}
            </div>
          </div>
        )}
      </Card>
    </>
  );
}
