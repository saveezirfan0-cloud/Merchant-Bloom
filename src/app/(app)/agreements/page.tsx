import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { Badge, Card, PageHeader, cx, input } from "@/components/ui";
import { dateOnly } from "@/lib/format";
import { today } from "@/lib/time";
import { accountOptions, partnerOptions, processorOptions } from "@/lib/people";
import { addAgreement, updateAgreement } from "./actions";

export const metadata: Metadata = { title: "Renewals" };
const minus = (d: string, n: number) => new Date(Date.parse(`${d}T00:00:00Z`) - n * 86_400_000).toISOString().slice(0, 10);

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
        <Card padded={false} className={s.isOwner ? "lg:col-span-2" : "lg:col-span-3"}><DataTable head={["Agreement", "Ends", "Give notice by", "Status"]} empty="No agreements recorded" rows={(data ?? []).map((a) => {
          const who = a.processors?.name ?? a.iso_partners?.name ?? a.referral_partners?.name ?? a.merchants?.dba_name ?? "—"; const notice = a.ends_on && minus(a.ends_on, a.notice_days);
          return [<><span className="font-medium text-slate-900">{a.title}</span><Muted>{who}{a.notes && ` · ${a.notes}`}</Muted></>, <>{dateOnly(a.ends_on)}{a.auto_renews && <Muted>renews by itself</Muted>}</>,
            <span key="n" className={cx(a.status === "active" && notice && notice <= now && "font-medium text-rose-600")}>{notice ? dateOnly(notice) : "—"}</span>,
            s.isOwner ? <ActionForm action={updateAgreement.bind(null, a.id)} submit="Save" variant="secondary" inline resetOnOk={false}><Select name="status" options={["active", "renewed", "ended"]} defaultValue={a.status} ariaLabel="Status" className="w-28" /><input type="date" name="ends_on" defaultValue={a.ends_on ?? ""} aria-label="Ends" className={input + " w-36"} /></ActionForm> : <Badge>{a.status}</Badge>]; })} /></Card>
        {s.isOwner && <Card title="Add an agreement"><ActionForm action={addAgreement} submit="Add agreement">
          <Field label="With"><Select name="party" empty="Choose…" required options={[...procs.map(([id, n]) => [`processor:${id}`, `${n} (processor)`] as const), ...partners.iso.map(([id, n]) => [`iso:${id}`, `${n} (ISO)`] as const), ...partners.referral.map(([id, n]) => [`referral:${id}`, `${n} (referral)`] as const), ...accounts.map(([id, n]) => [`merchant:${id}`, n] as const)]} /></Field>
          <Field label="Title" name="title" required placeholder="Reseller agreement" /><div className="grid grid-cols-2 gap-2"><Field label="Starts" type="date" name="starts_on" /><Field label="Ends" type="date" name="ends_on" /></div>
          <Field label="Notice (days before the end)" type="number" name="notice_days" defaultValue={60} min={0} max={730} /><Check name="auto_renews">Renews by itself unless notice is given</Check><Field label="Notes" name="notes" />
        </ActionForm></Card>}
      </div>
    </>
  );
}
