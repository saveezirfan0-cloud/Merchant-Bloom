import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, EmptyState, PageHeader, TextLink, table } from "@/components/ui";
import { DecisionForm } from "@/components/DecisionForm";
import { dateTime, money, periodLabel } from "@/lib/format";
import { lineTypeLabel } from "@/lib/csv";
import type { CorrectionRequest, IsoPartner, MerchantChangeRequest, RequestStatus, ResidualRow } from "@/lib/types";
import { decideCorrection } from "../residuals/actions";
import { decideMerchantChange } from "../merchants/actions";
import { Adjustments } from "./Adjustments";

export const metadata: Metadata = { title: "Approvals" };

const tone = (st: RequestStatus) => (st === "approved" ? "green" : st === "rejected" ? "red" : st === "pending" ? "amber" : "gray");

export default async function ApprovalsPage() {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data: cr }, { data: mr }, { data: partnersRaw }] = await Promise.all([
    supabase.from("correction_requests").select("*").order("requested_at", { ascending: false }).limit(100),
    supabase.from("merchant_change_requests").select("*").order("requested_at", { ascending: false }).limit(100),
    supabase.from("iso_partners").select("id, name"),
  ]);
  const corrections = (cr ?? []) as CorrectionRequest[];
  const changes = (mr ?? []) as MerchantChangeRequest[];
  const partners = new Map(((partnersRaw ?? []) as Pick<IsoPartner, "id" | "name">[]).map((p) => [p.id, p.name]));

  const lineIds = [...new Set(corrections.map((c) => c.residual_line_id))];
  const merchantIds = [...new Set(changes.map((c) => c.merchant_id))];
  const personIds = [...new Set([...corrections, ...changes].flatMap((r) => [r.requested_by, r.decided_by]).filter(Boolean))] as string[];
  const [{ data: linesRaw }, { data: merchantsRaw }, { data: peopleRaw }] = await Promise.all([
    lineIds.length ? supabase.from("residuals_view").select("*").in("id", lineIds) : Promise.resolve({ data: [] }),
    merchantIds.length ? supabase.from("merchants").select("id, dba_name, mid").in("id", merchantIds) : Promise.resolve({ data: [] }),
    personIds.length ? supabase.from("profiles").select("id, full_name, email").in("id", personIds) : Promise.resolve({ data: [] }),
  ]);
  const lines = new Map(((linesRaw ?? []) as ResidualRow[]).map((l) => [l.id, l]));
  const merchants = new Map(((merchantsRaw ?? []) as { id: string; dba_name: string; mid: string }[]).map((m) => [m.id, m]));
  const people = new Map(((peopleRaw ?? []) as { id: string; full_name: string | null; email: string }[]).map((p) => [p.id, p.full_name ?? p.email]));
  const who = (id: string | null) => (id ? people.get(id) ?? "—" : "—");
  const pname = (id: string | null) => (id ? partners.get(id) ?? "—" : "Unassigned");
  const split = (v: number | null) => (v === null ? "partner default" : `${v}%`);

  const pendingC = corrections.filter((c) => c.status === "pending");
  const pendingM = changes.filter((c) => c.status === "pending");
  const history = [
    ...corrections.filter((c) => c.status !== "pending").map((c) => ({ kind: "Correction" as const, at: c.decided_at ?? c.requested_at, r: c })),
    ...changes.filter((c) => c.status !== "pending").map((c) => ({ kind: "ISO / split" as const, at: c.decided_at ?? c.requested_at, r: c })),
  ].sort((a, b) => b.at.localeCompare(a.at)).slice(0, 50);

  return (
    <>
      <PageHeader title="Approvals"
        description={s.isOwner
          ? "Staff proposals that change money. Nothing here affects a residual, payout or split until you approve it."
          : "Your proposals and their status. Only the owner can approve changes to residuals, ISO assignments or splits."} />

      <Card title={`Corrections waiting · ${pendingC.length}`} padded={false}>
        {pendingC.length ? (
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr>
                <th className={table.th}>Residual line · reason</th><th className={table.thRight}>Current</th><th className={table.thRight}>Proposed</th>
                <th className={table.th}>{s.isOwner ? "Decision" : "Status"}</th>
              </tr></thead>
              <tbody>
                {pendingC.map((c) => {
                  const l = lines.get(c.residual_line_id);
                  return (
                    <tr key={c.id} className="align-top">
                      <td className={table.td}>
                        <TextLink href={`/residuals/${c.residual_line_id}`}>{l?.dba_name ?? "Line"}</TextLink>
                        <div className="text-xs text-slate-500">{l ? `${periodLabel(l.period)} · ${l.processor}${l.line_type !== "residual" ? ` · ${lineTypeLabel(l.line_type)}` : ""} · ${l.iso_partner_name ?? "Unassigned"}` : ""}</div>
                        <div className="mt-1.5 whitespace-normal text-slate-700">&ldquo;{c.reason}&rdquo;</div>
                        <div className="text-xs text-slate-400">Proposed by {who(c.requested_by)} · {dateTime(c.requested_at)}</div>
                      </td>
                      <td className={table.tdRight}>{money(l?.current_amount ?? c.amount_at_request)}</td>
                      <td className={table.tdRight + " font-semibold text-slate-900"}>{money(c.proposed_amount)}</td>
                      <td className={table.td + " w-[240px]"}>{s.isOwner
                        ? <DecisionForm compact action={decideCorrection.bind(null, c.id, c.residual_line_id)} />
                        : <Badge tone="amber">waiting for owner</Badge>}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        ) : <EmptyState title="No corrections waiting">Staff proposals appear here.</EmptyState>}
      </Card>

      <Adjustments isOwner={s.isOwner} />

      <Card title={`ISO / split changes waiting · ${pendingM.length}`} className="mt-6" padded={false}>
        {pendingM.length ? (
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr>
                <th className={table.th}>Merchant · reason</th><th className={table.th}>Change</th>
                <th className={table.th}>{s.isOwner ? "Decision" : "Status"}</th>
              </tr></thead>
              <tbody>
                {pendingM.map((c) => {
                  const m = merchants.get(c.merchant_id);
                  return (
                    <tr key={c.id} className="align-top">
                      <td className={table.td}><TextLink href={`/merchants/${c.merchant_id}`}>{m?.dba_name ?? "Merchant"}</TextLink><div className="font-mono text-xs text-slate-400">{m?.mid}</div>
                        <div className="mt-1.5 whitespace-normal text-slate-700">&ldquo;{c.reason}&rdquo;</div>
                        <div className="text-xs text-slate-400">Proposed by {who(c.requested_by)} · {dateTime(c.requested_at)}</div></td>
                      <td className={table.td + " whitespace-normal"}>
                        {c.change_iso && <div>ISO: {pname(c.old_iso_partner_id)} → <b>{pname(c.new_iso_partner_id)}</b></div>}
                        {c.change_split && <div>Split: {split(c.old_split_pct_override)} → <b>{split(c.new_split_pct_override)}</b></div>}
                      </td>
                      <td className={table.td + " w-[240px]"}>{s.isOwner
                        ? <DecisionForm compact action={decideMerchantChange.bind(null, c.id, c.merchant_id)} />
                        : <Badge tone="amber">waiting for owner</Badge>}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        ) : <EmptyState title="No ISO or split changes waiting" />}
      </Card>

      <Card title="Decided" className="mt-6" padded={false} description="Every proposal and decision is also in the audit log.">
        {history.length ? (
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>Type</th><th className={table.th}>What</th><th className={table.th}>Status</th><th className={table.th}>Proposed by</th><th className={table.th}>Decided</th></tr></thead>
              <tbody>
                {history.map(({ kind, r }) => (
                  <tr key={`${kind}-${r.id}`} className={table.row}>
                    <td className={table.td}>{kind}</td>
                    <td className={table.td + " whitespace-normal"}>
                      {"residual_line_id" in r
                        ? <><TextLink href={`/residuals/${r.residual_line_id}`}>{lines.get(r.residual_line_id)?.dba_name ?? "Line"}</TextLink> → {money(r.proposed_amount)}</>
                        : <><TextLink href={`/merchants/${r.merchant_id}`}>{merchants.get(r.merchant_id)?.dba_name ?? "Merchant"}</TextLink>
                            {r.change_iso && ` · ISO → ${pname(r.new_iso_partner_id)}`}{r.change_split && ` · split → ${split(r.new_split_pct_override)}`}</>}
                      {r.decision_note && <div className="text-xs text-slate-500">&ldquo;{r.decision_note}&rdquo;</div>}
                    </td>
                    <td className={table.td}><Badge tone={tone(r.status)}>{r.status}</Badge></td>
                    <td className={table.td}>{who(r.requested_by)}</td>
                    <td className={table.td}>{r.decided_at ? `${dateTime(r.decided_at)} · ${who(r.decided_by)}` : "—"}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : <EmptyState title="Nothing decided yet" />}
      </Card>
    </>
  );
}
