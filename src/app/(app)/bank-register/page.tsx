import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Pager, pageOf } from "@/components/Pager";
import { Badge, Card, PageHeader, TextLink, button, input } from "@/components/ui";
import { dateOnly, dateTime, words } from "@/lib/format";
import { can } from "@/lib/links";
import { accountOptions, team } from "@/lib/people";
import { addBankRef, verifyBankRef } from "./actions";

export const metadata: Metadata = { title: "Bank register" };
const SIZE = 50;

export default async function BankRegister({ searchParams }: { searchParams: Promise<{ merchant?: string; status?: string; page?: string }> }) {
  const s = await requireRole("owner", "staff"), sp = await searchParams, page = pageOf(sp.page), sb = await createClient();
  let q = sb.from("bank_references").select("*, merchants(id, dba_name, mid)", { count: "exact" }).order("entered_at", { ascending: false }).range((page - 1) * SIZE, page * SIZE - 1);
  if (sp.merchant) q = q.eq("merchant_id", sp.merchant);
  if (sp.status) q = q.eq("status", sp.status);
  const [{ data, count }, accounts, people, [edit]] = await Promise.all([q, accountOptions(), team(), can("money", "edit")]);
  return (
    <>
      <PageHeader title="Bank register" description="Which bank account each merchant uses, by last four digits and a reference to where the details are kept. Full numbers never enter the CRM, and a change counts only after a second person verifies it." />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className="lg:col-span-2" title={<form className="flex flex-wrap gap-2"><Select name="merchant" ariaLabel="Account" empty="Every account" options={accounts} defaultValue={sp.merchant} className="w-64" /><Select name="status" ariaLabel="Status" empty="Every status" options={["pending", "verified", "rejected", "replaced"]} defaultValue={sp.status} className="w-40" /><button className={button("secondary")}>Show</button></form>}>
          <DataTable head={["Account", "Bank", "Reference", "Status"]} empty="Nothing recorded" rowKeys={(data ?? []).map((b) => b.id)} rows={(data ?? []).map((b) => { const m = b.merchants as unknown as { id: string; dba_name: string; mid: string } | null; return [m ? <div key="m"><TextLink href={`/merchants/${m.id}`}>{m.dba_name}</TextLink><Muted>{m.mid} · {b.purpose === "settlement" ? "settlement" : "fee debits"}</Muted></div> : "—", <div key="b">{b.bank_name} ••{b.last4}<Muted>{words(b.account_type)}, {b.holder}</Muted></div>, <div key="r" className="text-xs">{b.external_ref}<Muted>{b.source}, from {dateOnly(b.effective_on)}</Muted></div>,
            <div key="s"><Badge tone={b.status === "verified" ? "green" : b.status === "pending" ? "amber" : b.status === "rejected" ? "red" : "gray"}>{b.status}</Badge><Muted>{b.verified_at ? `${people.name(b.verified_by)}, ${dateTime(b.verified_at)}: ${b.method}` : `Entered by ${people.name(b.entered_by)}`}</Muted>
              {s.isOwner && b.status === "pending" && b.entered_by !== s.userId && <ActionForm action={verifyBankRef.bind(null, b.id)} submit={null} className="mt-2"><input name="method" required minLength={5} placeholder="How it was verified, with whom" aria-label="How it was verified" className={input} /><div className="flex gap-2"><button name="decision" value="verify" className={button("primary", "px-2.5 py-1 text-xs")}>Verify</button><button name="decision" value="reject" className={button("danger", "px-2.5 py-1 text-xs")}>Reject</button></div></ActionForm>}</div>]; })} />
          <Pager path="/bank-register" query={sp} page={page} size={SIZE} total={count ?? 0} /></Card>
        {edit && <Card title="Record an account or a change"><ActionForm action={addBankRef} submit="Save for verification"><Field label="Merchant"><Select name="merchant_id" required empty="Choose…" options={accounts} defaultValue={sp.merchant} /></Field><Field label="Used for"><Select name="purpose" options={[["settlement", "Settlement deposits"], ["fee_debit", "Fee debits"]]} defaultValue="settlement" /></Field><Field label="Account holder" name="holder" required minLength={2} /><div className="grid grid-cols-2 gap-2"><Field label="Bank" name="bank_name" required minLength={2} /><Field label="Last four digits" name="last4" required pattern="\d{4}" maxLength={4} inputMode="numeric" /></div>
          <Field label="Kind"><Select name="account_type" options={["checking", "savings", "general_ledger"]} defaultValue="checking" /></Field><Field label="Reference to where the details are kept" name="external_ref" required minLength={3} placeholder="Processor portal, vault VLT-…" /><Field label="Where this came from" name="source" required minLength={3} placeholder="Signed change form" /><Field label="Takes effect" type="date" name="effective_on" required /></ActionForm></Card>}
      </div>
    </>
  );
}
