import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { History, People } from "@/components/People";
import { Alert, Badge, Card, PageHeader, TextLink, input } from "@/components/ui";
import { dateOnly, money, periodLabel, words } from "@/lib/format";
import { can } from "@/lib/links";
import { partnerOptions } from "@/lib/people";
import { today } from "@/lib/time";
import { setRelationship } from "../../../companies/actions";
import { closePartner, saveDetails } from "../../actions";

export const metadata: Metadata = { title: "Partner" };
const TAX = [["individual", "Individual"], ["sole_proprietor", "Sole proprietor"], ["partnership", "Partnership"], ["corporation", "Corporation"], ["llc", "LLC"]] as const;

export default async function Partner({ params }: { params: Promise<{ kind: string; id: string }> }) {
  const s = await requireRole("owner", "staff");
  const { kind, id } = await params;
  if (kind !== "iso" && kind !== "referral") notFound();
  const sb = await createClient(), col = kind === "iso" ? "iso_partner_id" : "referral_partner_id";
  const { data: p } = await sb.from(kind === "iso" ? "iso_partners" : "referral_partners").select("*").eq("id", id).maybeSingle();
  if (!p) notFound();
  const [{ data: d }, { data: accounts }, { data: logins }, { data: docs }, { data: agr }, { data: periods }, { data: up }, { data: hold }, all, [edit]] = await Promise.all([
    sb.from("partner_details").select("*").eq("partner_id", id).maybeSingle(), sb.from("merchants").select("id, mid, dba_name, processor, status, live_since, closed_on").eq(col, id).is("merged_into", null).order("dba_name").limit(200),
    sb.from("profiles").select("id, full_name, email, active").eq(col, id), sb.from("payee_documents").select("id, doc_type, status, uploaded_at, expires_on").eq("payee_kind", kind).eq("payee_id", id).order("id", { ascending: false }),
    sb.from("agreements").select("id, title, starts_on, ends_on, status").eq(col, id).order("starts_on", { ascending: false }), sb.from("payee_periods").select("period, earnings, true_up, carried_in, carried_out, payable").eq("payee_kind", kind).eq("payee_id", id).order("period", { ascending: false }).limit(12),
    sb.from("relationship_periods").select("parent_id, effective_from").eq("kind", "partner_parent").eq("child_id", id).is("effective_to", null).maybeSingle(), sb.rpc("payee_hold_reasons", { p_kind: kind, p_payee_id: id }), partnerOptions(), can("partners", "edit")]);
  const path = `/partners/${kind}/${id}`, parent = up ? all.iso.find((x) => x[0] === up.parent_id) : null;
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/partners">← Partners</TextLink>} title={p.name} description={<><span className="font-mono">{p.code}</span> <Badge tone={kind === "iso" ? "blue" : "violet"}>{kind === "iso" ? "ISO" : "referral partner"}</Badge> {d?.closed_on ? <Badge tone="red">closed {dateOnly(d.closed_on)}</Badge> : <Badge tone="green">active</Badge>}</>} actions={<TextLink href="/partners/tree">Agent tree</TextLink>} />
      {d?.closed_on && <div className="mb-6"><Alert tone="amber" title="This partner is closed">{d.closed_reason}. {s.isOwner && <TextLink href="/payouts">Decide any open amounts</TextLink>}</Alert></div>}
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          <Card title={`Accounts (${accounts?.length ?? 0})`} padded={false}><DataTable head={["Account", "Processor", "State"]} empty="No accounts" rows={(accounts ?? []).map((m) => [<div key="n"><TextLink href={`/merchants/${m.id}`}>{m.dba_name}</TextLink><Muted>{m.mid}</Muted></div>, m.processor ?? "—", m.closed_on ? <Badge key="s" tone="red">closed</Badge> : m.live_since ? <Badge key="s" tone="green">live</Badge> : <Badge key="s" tone="amber">{m.status}</Badge>])} /></Card>
          <Card title="Statements" description="Closed months. Earlier shortfalls are carried forward, never written off here." padded={false}><DataTable head={["Month", ">Earned", ">Earlier months", ">Carried in", ">Carried out", ">Payable"]} empty="No closed month yet" rows={(periods ?? []).map((x) => [periodLabel(x.period), money(x.earnings), money(x.true_up), money(x.carried_in), money(x.carried_out), money(x.payable)])} /></Card>
          <Card title="Agreements and papers" padded={false}><DataTable head={["Item", "Dates", "Status"]} empty="Nothing on file" rows={[...(agr ?? []).map((a) => [a.title, `${dateOnly(a.starts_on)} to ${dateOnly(a.ends_on)}`, <Badge key="s" tone={a.status === "active" ? "green" : "gray"}>{a.status}</Badge>]), ...(docs ?? []).map((x) => [x.doc_type === "w9" ? "W-9" : words(x.doc_type), <span key="d">{dateOnly(x.uploaded_at)}{x.expires_on ? `, valid to ${dateOnly(x.expires_on)}` : ""}</span>, <Badge key="s" tone={x.status === "verified" ? "green" : x.status === "rejected" ? "red" : "amber"}>{x.status}</Badge>])]} /></Card>
          <People kind={kind} id={id} />
        </div>
        <div className="space-y-6">
          <Card title="Payout check"><p className="text-sm">{(hold as string[] | null)?.length ? (hold as string[]).join(", ") : "Nothing is missing."}</p><Muted><TextLink href="/payouts">Payouts</TextLink></Muted></Card>
          <Card title="Works under"><div className="text-sm">{parent ? <TextLink href={`/partners/iso/${parent[0]}`}>{parent[1]}</TextLink> : "No one"}{up && <Muted>Since {dateOnly(up.effective_from)}</Muted>}</div>
            {s.isOwner && <details className="mt-3"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Change from a date</summary><ActionForm action={setRelationship.bind(null, "partner_parent", id, path)} submit="Record the change" variant="secondary" className="mt-2"><Field label="Parent"><Select name="parent" empty="No one" options={all.iso.filter((x) => x[0] !== id)} /></Field><Field label="Takes effect" type="date" name="effective" required defaultValue={today()} /><Field label="Reason" name="reason" required minLength={3} /></ActionForm><Muted>This changes no split and no access.</Muted></details>}</Card>
          <Card title="Logins"><ul className="space-y-1 text-sm">{(logins ?? []).map((u) => <li key={u.id}>{u.full_name ?? u.email} <Badge tone={u.active ? "green" : "gray"}>{u.active ? "active" : "stopped"}</Badge></li>)}{!logins?.length && <li className="text-slate-500">None</li>}</ul></Card>
          {edit && <Card title="Address and tax type"><ActionForm action={saveDetails.bind(null, kind, id)} resetOnOk={false}><Field label="Phone" name="phone" defaultValue={d?.phone ?? ""} /><Field label="Street" name="street" defaultValue={d?.street ?? ""} /><div className="grid grid-cols-3 gap-2"><Field label="City" name="city" defaultValue={d?.city ?? ""} /><Field label="State" name="state" maxLength={2} defaultValue={d?.state ?? ""} /><Field label="ZIP" name="postal_code" defaultValue={d?.postal_code ?? ""} /></div><Field label="Tax type"><Select name="tax_type" empty="Not known yet" options={TAX} defaultValue={d?.tax_type} /></Field><Field label="Notes" hint="No tax or bank numbers"><textarea name="notes" rows={3} defaultValue={d?.notes ?? ""} className={input} /></Field></ActionForm></Card>}
          {s.isOwner && !d?.closed_on && <Card title="Close this partner" description="Stops their logins. Accounts, statements and history stay."><ActionForm action={closePartner.bind(null, kind, id)} submit="Close partner" variant="danger" confirm={`Close ${p.name}? Their logins stop now.`}><Field label="From" type="date" name="on" required defaultValue={today()} /><Field label="Reason" name="reason" required minLength={3} /></ActionForm></Card>}
          <History refs={[{ kind: "partner_parent", side: "child", id, parent: "iso", child: kind }, ...(kind === "iso" ? [{ kind: "partner_parent", side: "parent" as const, id, parent: "iso" as const, child: "iso" as const }] : [])]} />
        </div>
      </div>
    </>
  );
}
