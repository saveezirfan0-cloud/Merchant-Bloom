import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { Badge, Card, PageHeader, cx, input } from "@/components/ui";
import { dateOnly, money } from "@/lib/format";
import { today } from "@/lib/time";
import { accountOptions, partnerOptions, processorOptions } from "@/lib/people";
import { addAgreement, saveTerms, updateAgreement } from "./actions";

export const metadata: Metadata = { title: "Renewals" };
const minus = (d: string, n: number) => new Date(Date.parse(`${d}T00:00:00Z`) - n * 86_400_000).toISOString().slice(0, 10);

type Terms = { etf_kind: string | null; etf_amount: number | null; etf_formula: string | null; etf_expires_on: string | null; reserve_terms: string | null; settlement_terms: string | null };
const etf = (a: Terms) => (!a.etf_kind || (a.etf_kind !== "none" && a.etf_amount === null && !a.etf_formula) ? "Early termination fee not recorded" : a.etf_kind === "none" ? "No early termination fee" : `Early termination: ${a.etf_kind === "amount" ? money(a.etf_amount) : a.etf_kind === "percent" ? `${a.etf_amount}%` : a.etf_formula}${a.etf_expires_on ? ` until ${dateOnly(a.etf_expires_on)}` : ""}`);
const TermFields = ({ a }: { a?: Terms }) => <><div className="grid grid-cols-2 gap-2"><Field label="Early termination fee"><Select name="etf_kind" options={[["", "Not recorded"], ["none", "None"], ["amount", "Fixed amount"], ["percent", "Percentage"], ["formula", "As written"]]} defaultValue={a?.etf_kind} /></Field><Field label="Amount or percent" name="etf_amount" inputMode="decimal" defaultValue={a?.etf_amount ?? ""} /><Field label="Fee ends on" type="date" name="etf_expires_on" defaultValue={a?.etf_expires_on ?? ""} /><Field label="Fee as written" name="etf_formula" defaultValue={a?.etf_formula ?? ""} /></div><Field label="Reserve terms" name="reserve_terms" defaultValue={a?.reserve_terms ?? ""} /><Field label="Settlement terms" name="settlement_terms" defaultValue={a?.settlement_terms ?? ""} /></>;

export default async function Agreements() {
  const s = await requireRole("owner", "staff");
  const sb = await createClient();
  const [{ data }, procs, partners, accounts] = await Promise.all([
    sb.from("agreements").select("*, processors(name), iso_partners(name), referral_partners(name), merchants(dba_name)").order("status").order("ends_on", { nullsFirst: false }), processorOptions(), partnerOptions(), accountOptions()]);
  const now = today();
  return (
    <>
      <PageHeader title="Renewals" description="Processor, partner and merchant agreements with their end and notice dates. You are alerted before a notice date passes." />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className={s.isOwner ? "lg:col-span-2" : "lg:col-span-3"}><DataTable head={["Agreement", "Ends", "Give notice by", "Status"]} empty="No agreements recorded" rowKeys={(data ?? []).map((a) => a.id)} rows={(data ?? []).map((a) => {
          const who = a.processors?.name ?? a.iso_partners?.name ?? a.referral_partners?.name ?? a.merchants?.dba_name ?? "—"; const notice = a.ends_on && minus(a.ends_on, a.notice_days);
          return [<><span className="font-medium text-slate-900">{a.title}</span><Muted>{who}{a.notes && ` · ${a.notes}`}</Muted><Muted>{etf(a)}{a.reserve_terms && `. Reserve: ${a.reserve_terms}`}{a.settlement_terms && `. Settlement: ${a.settlement_terms}`}</Muted>{s.isOwner && <details className="mt-1"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Change terms</summary><ActionForm action={saveTerms.bind(null, a.id)} submit="Save terms" variant="secondary" resetOnOk={false} className="mt-2"><TermFields a={a} /></ActionForm></details>}</>, <>{dateOnly(a.ends_on)}{a.auto_renews && <Muted>renews by itself</Muted>}</>,
            <span key="n" className={cx(a.status === "active" && notice && notice <= now && "font-medium text-rose-600")}>{notice ? dateOnly(notice) : "—"}</span>,
            s.isOwner ? <ActionForm action={updateAgreement.bind(null, a.id)} submit="Save" variant="secondary" inline resetOnOk={false}><Select name="status" options={["active", "renewed", "ended"]} defaultValue={a.status} ariaLabel="Status" className="w-28" /><input type="date" name="ends_on" defaultValue={a.ends_on ?? ""} required aria-label="Ends" className={input + " w-36"} /></ActionForm> : <Badge>{a.status}</Badge>]; })} /></Card>
        {s.isOwner && <Card title="Add an agreement"><ActionForm action={addAgreement} submit="Add agreement">
          <Field label="With"><Select name="party" empty="Choose…" required options={[...procs.map(([id, n]) => [`processor:${id}`, `${n} (processor)`] as const), ...partners.iso.map(([id, n]) => [`iso:${id}`, `${n} (ISO)`] as const), ...partners.referral.map(([id, n]) => [`referral:${id}`, `${n} (referral)`] as const), ...accounts.map(([id, n]) => [`merchant:${id}`, n] as const)]} /></Field>
          <Field label="Title" name="title" required placeholder="Reseller agreement" /><div className="grid grid-cols-2 gap-2"><Field label="Starts" type="date" name="starts_on" /><Field label="Ends *" type="date" name="ends_on" required /></div>
          <Field label="Notice (days before the end)" type="number" name="notice_days" defaultValue={60} min={0} max={730} /><Check name="auto_renews">Renews by itself unless notice is given</Check><TermFields /><Field label="Notes" name="notes" />
        </ActionForm></Card>}
      </div>
    </>
  );
}
