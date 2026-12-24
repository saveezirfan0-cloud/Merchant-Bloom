import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Card, PageHeader, TextLink, input, label, table } from "@/components/ui";
import { pct } from "@/lib/format";
import type { IsoPartner } from "@/lib/types";
import { NewPartnerForm, SplitForm } from "./PartnerForms";
import { saveBrand, createPartner, createReferralPartner, updatePartnerSplit } from "./actions";
import { ActionForm } from "@/components/ActionForm";

export const metadata: Metadata = { title: "Partners" };

export default async function PartnersPage() {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data: pRaw }, { data: merchants }, { data: users }, { data: refs }] = await Promise.all([
    supabase.from("iso_partners").select("*").order("name"),
    supabase.from("merchants").select("iso_partner_id, referral_partner_id, split_pct_override"),
    supabase.from("profiles").select("iso_partner_id, referral_partner_id, role, active").in("role", ["iso", "referral"]),
    supabase.from("referral_partners").select("*").order("name"),
  ]);
  const partners = (pRaw ?? []) as IsoPartner[];
  const mCount = (id: string) => (merchants ?? []).filter((m) => m.iso_partner_id === id).length;
  const oCount = (id: string) => (merchants ?? []).filter((m) => m.iso_partner_id === id && m.split_pct_override !== null).length;
  const uCount = (id: string) => (users ?? []).filter((u) => u.role === "iso" && u.iso_partner_id === id && u.active).length;

  return (
    <>
      <PageHeader title="Partners" description="Each partner's users see only the merchants assigned to that partner. The default split is the share of each residual paid to the partner; merchants can override it." actions={<TextLink href="/partners/tree">Agent tree</TextLink>} />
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
                    <TextLink href={`/partners/iso/${p.id}`}>{p.name}</TextLink>
                    {s.isOwner && <details className="mt-1 text-xs text-slate-500"><summary className="cursor-pointer">Portal branding{p.brand_name ? `: ${p.brand_name}` : ""}</summary><ActionForm action={saveBrand.bind(null, p.id)} inline submit="Save" variant="secondary" resetOnOk={false} className="mt-2"><input name="brand_name" aria-label="Portal name" placeholder="Portal name" defaultValue={p.brand_name ?? ""} maxLength={60} className={input + " w-44"} /><input name="brand_color" aria-label="Portal color" type="color" defaultValue={p.brand_color ?? "#059669"} className="h-9 w-12 rounded" /></ActionForm></details>}
                    <div className="text-xs text-slate-500">{[p.contact_name, p.contact_email].filter(Boolean).join(" · ") || "—"}</div>
                  </td>
                  <td className={table.td + " font-mono text-xs"}>{p.code}</td>
                  <td className={table.tdRight}>{mCount(p.id)}{oCount(p.id) > 0 && <div className="text-xs text-slate-500">{oCount(p.id)} override</div>}</td>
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

      <h2 className="mb-3 mt-8 text-sm font-semibold text-slate-900">Referral partners</h2>
      <div className="grid gap-6 lg:grid-cols-3">
        <Card className={s.isOwner ? "lg:col-span-2" : "lg:col-span-3"} padded={false}>
          <table className={table.table + " w-full"}>
            <thead><tr><th className={table.th}>Referral partner</th><th className={table.th}>Code</th><th className={table.thRight}>Merchants</th><th className={table.thRight}>Logins</th></tr></thead>
            <tbody>
              {(refs ?? []).map((r) => (
                <tr key={r.id} className={table.row}>
                  <td className={table.td}><TextLink href={`/partners/referral/${r.id}`}>{r.name}</TextLink><div className="text-xs text-slate-500">{[r.contact_name, r.contact_email].filter(Boolean).join(" · ") || "—"}</div></td>
                  <td className={table.td + " font-mono text-xs"}>{r.code}</td>
                  <td className={table.tdRight}>{(merchants ?? []).filter((m) => m.referral_partner_id === r.id).length}</td>
                  <td className={table.tdRight}>{(users ?? []).filter((u) => u.referral_partner_id === r.id && u.active).length}</td>
                </tr>
              ))}
              {!refs?.length && <tr><td className={table.td + " text-slate-500"} colSpan={4}>No referral partners yet.</td></tr>}
            </tbody>
          </table>
          <p className="border-t border-slate-100 px-5 py-3 text-xs text-slate-500">Referral shares are set per merchant or partner on the Split rules page. A referral login sees only its own referrals and earnings.</p>
        </Card>
        {s.isOwner && (
          <Card title="Add referral partner">
            <ActionForm action={createReferralPartner} submit="Add">
              <div className="space-y-3">
                <div><label className="block"><span className={label}>Name</span><input name="name" required className={input} /></label></div>
                <div><label className="block"><span className={label}>Code</span><input name="code" required maxLength={20} className={input + " font-mono uppercase"} /></label></div>
                <div><label className="block"><span className={label}>Contact name</span><input name="contact_name" className={input} /></label></div>
                <div><label className="block"><span className={label}>Contact email</span><input name="contact_email" type="email" className={input} /></label></div>
              </div>
            </ActionForm>
          </Card>
        )}
      </div>
    </>
  );
}
