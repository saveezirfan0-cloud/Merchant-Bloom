import { PartyDocs } from "@/components/PartyDocs";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound, redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, TextLink, button, statusTone, table } from "@/components/ui";
import { dateOnly, money, pct, periodLabel } from "@/lib/format";
import { accountsFor } from "@/lib/people";
import type { IsoPartner, Merchant, MerchantChangeRequest, ResidualRow } from "@/lib/types";
import { lineTypeLabel } from "@/lib/csv";
import { DecisionForm } from "@/components/DecisionForm";
import { MerchantChangeForm } from "./MerchantChangeForm";
import { cancelMerchantChange, decideMerchantChange, proposeMerchantChange } from "../actions";
import { Account360 } from "./Account360";

export const metadata: Metadata = { title: "Merchant" };

export default async function MerchantDetail({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const s = await requireRole("owner", "staff", "iso");
  if (s.isReferral) redirect("/referrals");
  const supabase = await createClient();

  // RLS: an ISO partner opening another partner's merchant gets no row -> 404.
  const { data: merchant } = await supabase.from(accountsFor(s.role)).select("*").eq("id", id).maybeSingle<Merchant>();
  if (!merchant) notFound();

  const [{ data: partner }, { data: linesRaw }, { data: note }, { data: allPartners }, { data: reqRaw }, { data: assignee }] = await Promise.all([
    merchant.iso_partner_id
      ? supabase.from("iso_partners").select("*").eq("id", merchant.iso_partner_id).maybeSingle<IsoPartner>()
      : Promise.resolve({ data: null }),
    supabase.from("residuals_view").select("*").eq("merchant_id", id).order("period", { ascending: false }),
    // Staff-only table: RLS returns nothing for ISO users.
    s.isStaff
      ? supabase.from("merchant_notes").select("notes").eq("merchant_id", id).maybeSingle<{ notes: string }>()
      : Promise.resolve({ data: null }),
    s.isStaff ? supabase.from("iso_partners").select("*").order("name") : Promise.resolve({ data: [] }),
    s.isStaff
      ? supabase.from("merchant_change_requests").select("*").eq("merchant_id", id).order("id", { ascending: false }).limit(10)
      : Promise.resolve({ data: [] }),
    s.isStaff && merchant.assigned_to
      ? supabase.from("profiles").select("full_name, email").eq("id", merchant.assigned_to).maybeSingle<{ full_name: string | null; email: string }>()
      : Promise.resolve({ data: null }),
  ]);
  const partners = (allPartners ?? []) as IsoPartner[];
  const partnerName = (pid: string | null) => (pid ? partners.find((p) => p.id === pid)?.name ?? "—" : "Unassigned");
  const requests = (reqRaw ?? []) as MerchantChangeRequest[];
  const pendingChange = requests.find((r) => r.status === "pending") ?? null;
  const people = new Map<string, string>();
  const ids = [...new Set(requests.flatMap((r) => [r.requested_by, r.decided_by]).filter(Boolean))] as string[];
  if (ids.length) {
    const { data } = await supabase.from("profiles").select("id, full_name, email").in("id", ids);
    (data ?? []).forEach((p: { id: string; full_name: string | null; email: string }) => people.set(p.id, p.full_name ?? p.email));
  }
  const describe = (r: MerchantChangeRequest) => [
    r.change_iso ? `ISO: ${partnerName(r.old_iso_partner_id)} → ${partnerName(r.new_iso_partner_id)}` : null,
    r.change_split ? `Split override: ${r.old_split_pct_override ?? "default"}${r.old_split_pct_override !== null ? "%" : ""} → ${r.new_split_pct_override ?? "default"}${r.new_split_pct_override !== null ? "%" : ""}` : null,
  ].filter(Boolean).join(" · ");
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
    ["Location", [merchant.location_name, merchant.city ? `${merchant.city}, ${merchant.state ?? ""}` : null].filter(Boolean).join(" · ") || "—"],
  ];
  if (s.isStaff) {
    info.push(
      ["Assigned to", assignee ? assignee.full_name ?? assignee.email : "—"],
      ["Source", merchant.source ?? "—"],
      ["Documents due", merchant.documents_due ?? "—"],
      ["Last contact", dateOnly(merchant.last_contact_at)],
      ["Next action", merchant.next_action ? `${merchant.next_action}${merchant.next_action_due ? ` · ${dateOnly(merchant.next_action_due)}` : ""}` : "—"],
    );
    if (!merchant.iso_partner_id) info.push(["House account", merchant.house_approved ? <Badge key="h" tone="green">approved</Badge> : <Badge key="h" tone="amber">not approved — residuals held</Badge>]);
    if (merchant.restricted) info.push(["Visibility", <Badge key="r" tone="violet">restricted</Badge>]);
  }

  return (
    <>
      <PageHeader eyebrow={<TextLink href="/merchants">← Merchants</TextLink>}
        title={merchant.dba_name}
        description={<span className="flex items-center gap-2"><Badge tone={statusTone(merchant.status)}>{merchant.status}</Badge> MID {merchant.mid}</span>}
        actions={s.isStaff ? <Link href={`/merchants/${id}/edit`} className={button("secondary")}>Edit merchant</Link> : undefined} />

      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-1">
        <Card title="Details">
          <dl className="space-y-3 text-sm">
            {info.map(([k, v]) => (
              <div key={k} className="flex justify-between gap-4">
                <dt className="text-slate-500">{k}</dt><dd className="text-right font-medium text-slate-900">{v}</dd>
              </div>
            ))}
          </dl>
          {s.isStaff && note?.notes && (
            <div className="mt-4 rounded-lg bg-slate-50 p-3 text-sm text-slate-600">
              <div className="mb-1 text-xs font-semibold uppercase tracking-wide text-slate-500">Internal notes · staff only</div>
              <p className="whitespace-pre-wrap">{note.notes}</p>
            </div>
          )}
        </Card>

        {s.isStaff && <><Account360 merchant={merchant} isOwner={s.isOwner} part="side" /><PartyDocs kind="merchant" id={id} /></>}

        {pendingChange && (
          <Card title="ISO / split change waiting for approval">
            <div className="space-y-2 text-sm">
              <p className="font-medium text-slate-900">{describe(pendingChange)}</p>
              <p className="text-slate-700">&ldquo;{pendingChange.reason}&rdquo;</p>
              <p className="text-xs text-slate-500">Proposed by {people.get(pendingChange.requested_by ?? "") ?? "staff"}. Nothing changes until the owner approves.</p>
              {s.isOwner && <DecisionForm action={decideMerchantChange.bind(null, pendingChange.id, id)} />}
              {!s.isOwner && pendingChange.requested_by === s.userId && (
                <form action={cancelMerchantChange.bind(null, pendingChange.id, id)}><button className={button("secondary")}>Withdraw proposal</button></form>
              )}
            </div>
          </Card>
        )}
        {s.isStaff && !s.isOwner && !pendingChange && (
          <Card title="Propose ISO / split change" description="Changes to who earns from this merchant need the owner's approval.">
            <MerchantChangeForm action={proposeMerchantChange.bind(null, id)} partners={partners}
              currentIso={merchant.iso_partner_id} currentSplit={merchant.split_pct_override} />
          </Card>
        )}
        {s.isStaff && requests.some((r) => r.status !== "pending") && (
          <Card title="Change history">
            <ul className="space-y-3 text-sm">
              {requests.filter((r) => r.status !== "pending").map((r) => (
                <li key={r.id}>
                  <div className="flex flex-wrap items-center gap-2"><span>{describe(r)}</span>
                    <Badge tone={r.status === "approved" ? "green" : r.status === "rejected" ? "red" : "gray"}>{r.status}</Badge></div>
                  <p className="text-xs text-slate-500">&ldquo;{r.reason}&rdquo; · {people.get(r.requested_by ?? "") ?? "—"}{r.decided_by && r.status !== "cancelled" ? ` · decided by ${people.get(r.decided_by) ?? "owner"}` : ""}{r.decision_note ? ` · “${r.decision_note}”` : ""}</p>
                </li>
              ))}
            </ul>
          </Card>
        )}
        </div>

        <div className="space-y-6 lg:col-span-2">
        <Card title="Residual history" padded={false}
          description={`${new Set(lines.map((l) => l.period)).size} month(s)${lines.length > new Set(lines.map((l) => l.period)).size ? `, ${lines.length} lines` : ""} · ${money(total)} total residual · ${money(payout)} ISO payout`}>
          {lines.length ? (
            <div className={table.wrap}>
              <table className={table.table + " w-full"}>
                <thead><tr>
                  <th className={table.th}>Month</th>
                  <th className={table.thRight}>Volume</th><th className={table.thRight}>Original</th>
                  <th className={table.thRight}>Current</th><th className={table.thRight}>Split</th><th className={table.thRight}>ISO payout</th>
                </tr></thead>
                <tbody>
                  {lines.map((l) => (
                    <tr key={l.id} className={table.row}>
                      <td className={table.td}><TextLink href={`/residuals/${l.id}`}>{periodLabel(l.period)}</TextLink>
                        <div className="text-xs text-slate-500">{l.line_type !== "residual" ? `${lineTypeLabel(l.line_type)} · ` : ""}{l.processor}</div></td>
                      <td className={table.tdRight}>{money(l.volume)}</td>
                      <td className={table.tdRight + (l.correction_count ? " text-slate-500 line-through decoration-slate-300" : "")}>{money(l.original_amount)}</td>
                      <td className={table.tdRight + " font-medium text-slate-900"}>{money(l.current_amount)}{l.correction_count > 0 && <div><Badge tone="amber">{l.correction_count} correction{l.correction_count > 1 ? "s" : ""}</Badge></div>}</td>
                      <td className={table.tdRight}>{pct(l.split_pct)}</td>
                      <td className={table.tdRight}>{money(l.iso_payout)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ) : <EmptyState title="No residuals imported for this merchant yet" />}
        </Card>
        {s.isStaff && <Account360 merchant={merchant} isOwner={s.isOwner} part="main" />}
        </div>
      </div>
    </>
  );
}
