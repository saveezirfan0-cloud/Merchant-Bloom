import { redirect } from "next/navigation";
import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, TextLink, button, input, statusTone, table } from "@/components/ui";
import { dateOnly, pct } from "@/lib/format";
import { accountsFor, programOptions, team } from "@/lib/people";
import { Select } from "@/components/fields";
import type { IsoPartner, Merchant } from "@/lib/types";

export const metadata: Metadata = { title: "Merchants" };
const PAGE_SIZE = 50;
const SORT = { name: ["dba_name", true], newest: ["opened_on", false], oldest: ["opened_on", true], due: ["next_action_due", true] } as const;
const day = (v?: string) => (v && /^\d{4}-\d{2}-\d{2}$/.test(v) && !Number.isNaN(Date.parse(v)) ? v : null);
type SP = { q?: string; iso?: string; status?: string; program?: string; person?: string; from?: string; to?: string; sort?: string; page?: string };

export default async function MerchantsPage({ searchParams }: { searchParams: Promise<SP> }) {
  const sp = await searchParams;
  const s = await requireRole("owner", "staff", "iso");
  if (s.isReferral) redirect("/referrals");
  const supabase = await createClient();
  const page = Math.max(1, Number(sp.page) || 1);
  const q = (sp.q ?? "").replace(/[%,()*\\]/g, " ").trim();

  const { data: partnersRaw } = await supabase.from("iso_partners").select("*").order("name");
  const partners = (partnersRaw ?? []) as IsoPartner[];
  const partnerById = new Map(partners.map((p) => [p.id, p]));

  const [programs, people] = s.isStaff ? await Promise.all([programOptions(), team()]) : [[], null];
  // Next action and assignment are internal, so a partner cannot sort or filter by them.
  const [col, up] = SORT[sp.sort === "due" && !s.isStaff ? "name" : (sp.sort as keyof typeof SORT)] ?? SORT.name;
  let query = supabase.from(accountsFor(s.role)).select("*", { count: "exact" }).order(col, { ascending: up, nullsFirst: false }).order("id").range((page - 1) * PAGE_SIZE, page * PAGE_SIZE - 1);
  if (q) query = query.or(`dba_name.ilike.%${q}%,mid.ilike.%${q}%,legal_name.ilike.%${q}%`);
  if (s.isStaff && sp.iso === "none") query = query.is("iso_partner_id", null);
  else if (s.isStaff && sp.iso) query = query.eq("iso_partner_id", sp.iso);
  if (sp.status) query = query.eq("status", sp.status);
  if (s.isStaff && sp.program) query = query.eq("program_id", sp.program);
  if (s.isStaff && sp.person) query = query.eq("assigned_to", sp.person);
  if (day(sp.from)) query = query.gte("opened_on", sp.from!);
  if (day(sp.to)) query = query.lte("opened_on", sp.to!);
  const { data, count } = await query;
  const merchants = (data ?? []) as Merchant[];
  const pages = Math.max(1, Math.ceil((count ?? 0) / PAGE_SIZE));
  const qs = (p: number) => new URLSearchParams(Object.entries({ ...sp, page: String(p) }).filter((e): e is [string, string] => Boolean(e[1]))).toString();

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
          {people && <>
            <Select name="program" ariaLabel="Program" empty="Every program" options={programs.map((p) => [p.id, p.label] as const)} defaultValue={sp.program} className="w-44" />
            <Select name="person" ariaLabel="Assigned to" empty="Anyone" options={people.options} defaultValue={sp.person} className="w-40" />
          </>}
          <input type="date" name="from" aria-label="Opened from" defaultValue={sp.from} className={input + " max-w-[150px]"} /><input type="date" name="to" aria-label="Opened to" defaultValue={sp.to} className={input + " max-w-[150px]"} />
          <Select name="sort" ariaLabel="Order" options={[["name", "Name"], ["newest", "Newest first"], ["oldest", "Oldest first"], ...(s.isStaff ? [["due", "Next action due"] as const] : [])]} defaultValue={sp.sort ?? "name"} className="w-36" />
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
                {s.isStaff && <th className={table.th}>Next action</th>}<th className={table.thRight}>Split</th><th className={table.th}>Opened</th>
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
                      {s.isStaff && <td className={table.td}>{m.next_action ?? "—"}{m.next_action_due && <div className="text-xs text-slate-500">{dateOnly(m.next_action_due)}</div>}</td>}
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
