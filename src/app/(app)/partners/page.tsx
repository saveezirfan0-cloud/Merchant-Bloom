import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Card, PageHeader, TextLink, table } from "@/components/ui";
import { pct } from "@/lib/format";
import type { IsoPartner } from "@/lib/types";
import { NewPartnerForm, SplitForm } from "./PartnerForms";
import { createPartner, updatePartnerSplit } from "./actions";

export const metadata: Metadata = { title: "ISO partners" };

export default async function PartnersPage() {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data: pRaw }, { data: merchants }, { data: users }] = await Promise.all([
    supabase.from("iso_partners").select("*").order("name"),
    supabase.from("merchants").select("iso_partner_id, split_pct_override"),
    supabase.from("profiles").select("iso_partner_id, active").eq("role", "iso"),
  ]);
  const partners = (pRaw ?? []) as IsoPartner[];
  const mCount = (id: string) => (merchants ?? []).filter((m) => m.iso_partner_id === id).length;
  const oCount = (id: string) => (merchants ?? []).filter((m) => m.iso_partner_id === id && m.split_pct_override !== null).length;
  const uCount = (id: string) => (users ?? []).filter((u) => u.iso_partner_id === id && u.active).length;

  return (
    <>
      <PageHeader title="ISO partners" description="Each partner's users see only the merchants assigned to that partner. The default split is the share of each residual paid to the partner; merchants can override it." />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card className={s.isOwner ? "lg:col-span-2" : "lg:col-span-3"} padded={false}>
          <table className={table.table + " w-full"}>
            <thead><tr>
              <th className={table.th}>Partner</th><th className={table.th}>Code</th>
              <th className={table.thRight}>Merchants</th><th className={table.thRight}>Logins</th>
              <th className={table.thRight}>Default split</th>
            </tr></thead>
            <tbody>
              {partners.map((p) => (
                <tr key={p.id} className={table.row}>
                  <td className={table.td}>
                    <TextLink href={`/merchants?iso=${p.id}`}>{p.name}</TextLink>
                    <div className="text-xs text-slate-400">{[p.contact_name, p.contact_email].filter(Boolean).join(" · ") || "—"}</div>
                  </td>
                  <td className={table.td + " font-mono text-xs"}>{p.code}</td>
                  <td className={table.tdRight}>{mCount(p.id)}{oCount(p.id) > 0 && <div className="text-xs text-slate-400">{oCount(p.id)} override</div>}</td>
                  <td className={table.tdRight}>{uCount(p.id)}</td>
                  <td className={table.tdRight}>{s.isOwner ? <SplitForm action={updatePartnerSplit.bind(null, p.id)} value={Number(p.default_split_pct)} /> : pct(p.default_split_pct)}</td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className="border-t border-slate-100 px-5 py-3 text-xs text-slate-500">
            Changing a split applies to future imports only — months already imported keep the split they were calculated with, so past statements never change silently.
          </p>
        </Card>
        {s.isOwner && <Card title="Add ISO partner"><NewPartnerForm action={createPartner} /></Card>}
      </div>
    </>
  );
}
