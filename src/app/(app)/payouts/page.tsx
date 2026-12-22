import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Alert, Badge, Card, EmptyState, PageHeader, input, table } from "@/components/ui";
import { dateOnly, dateTime, money, periodLabel } from "@/lib/format";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { today } from "@/lib/time";
import { approveBatch, buildBatch, decideTermination, enterBank, grantException, recordDocument, recordOutcome, releaseItem, revokeException, setRequirement, verifyBank, verifyDocument } from "./actions";

export const metadata: Metadata = { title: "Payouts" };

const DOCS = [["id", "Photo ID"], ["agreement", "Signed agreement"], ["w9", "W-9"], ["bank_proof", "Bank proof"]] as const;

export default async function PayoutsPage() {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data: partners }, { data: refs }, { data: docs }, { data: banks }, { data: batches }, { data: items }, { data: transfers }, { data: reqs }, { data: excs }, { data: ended }, { data: staff }] = await Promise.all([
    supabase.from("iso_partners").select("id, name").order("name"),
    supabase.from("referral_partners").select("id, name").order("name"),
    supabase.from("payee_documents").select("*").order("id", { ascending: false }),
    supabase.from("payee_bank_accounts").select("*").order("id", { ascending: false }),
    supabase.from("payout_batches").select("*").order("created_at", { ascending: false }).limit(24),
    supabase.from("payout_items").select("*"),
    supabase.from("payout_transfers").select("*").order("attempt", { ascending: false }),
    supabase.from("payee_requirements").select("*"),
    supabase.from("payee_exceptions").select("*").is("revoked_at", null).gte("expires_on", today()),
    supabase.from("termination_reviews").select("*").order("id", { ascending: false }),
    supabase.from("profiles").select("id, full_name, email").in("role", ["owner", "staff"]),
  ]);
  const payees = [...(partners ?? []).map((p) => ({ kind: "iso", ...p })), ...(refs ?? []).map((p) => ({ kind: "referral", ...p })),
    // Staff appear once they earn something or have payout details on file.
    ...(staff ?? []).filter((p) => [items, docs, banks].some((l) => (l ?? []).some((x) => x.payee_kind === "staff" && x.payee_id === p.id))).map((p) => ({ kind: "staff", id: p.id as string, name: (p.full_name ?? p.email) as string }))];
  const rule = (kind: string, id: string, doc: string) => { const l = (reqs ?? []).filter((r) => r.payee_kind === kind && r.doc_type === doc); return l.find((r) => r.payee_id === id) ?? l.find((r) => !r.payee_id); };
  const holds = await Promise.all(payees.map(async (p) => (await supabase.rpc("payee_hold_reasons", { p_kind: p.kind, p_payee_id: p.id })).data as string[] | null));
  const name = (kind: string, id: string) => payees.find((p) => p.kind === kind && p.id === id)?.name ?? id.slice(0, 8);
  const lastMonth = new Date(Date.UTC(new Date().getUTCFullYear(), new Date().getUTCMonth() - 1, 1)).toISOString().slice(0, 7);

  return (
    <>
      <PageHeader title="Payouts" description="Payouts are simulated: releasing creates a reference, no money moves. A payee stays on hold until ID, agreement, W-9 and bank proof are verified, and a bank change is verified by someone other than the person who entered it." />
      <Alert tone="blue">Each payee and month can be paid once, whichever run (weekly or monthly) includes it, and a retry returns the same reference. If the bank outcome is unknown, the payout stays pending. Only a payout the bank confirmed as failed can be sent again, with a new reference.</Alert>

      <Card title="Payout runs" className="mt-6" padded={false}
        action={s.isOwner && (
          <ActionForm action={buildBatch} inline submit="Build run" variant="secondary">
            <input type="month" name="period" aria-label="Month" defaultValue={lastMonth} className={input + " w-40"} />
            <select name="cadence" aria-label="How often" className={input + " w-44"}><option value="monthly">Monthly</option><option value="biweekly">Every two weeks</option><option value="weekly">Weekly</option></select>
          </ActionForm>)}>
        {!batches?.length ? <EmptyState title="No payout runs">Close partner statements on the Deposits &amp; statements page first.</EmptyState> : (
          <table className={table.table + " w-full"}>
            <thead><tr><th className={table.th}>Run</th><th className={table.th}>Payee</th><th className={table.thRight}>Amount</th><th className={table.th}>Status</th><th className={table.th}><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{batches.flatMap((b) => {
              const its = (items ?? []).filter((i) => i.batch_id === b.id && i.status !== "removed");
              const head = (
                <tr key={b.id} className="bg-slate-50">
                  <td className={table.td} colSpan={3}><b>{periodLabel(b.period)}</b> · {b.cadence} · created {dateTime(b.created_at)}</td>
                  <td className={table.td}><Badge tone={b.status === "approved" ? "green" : "amber"}>{b.status}</Badge>{b.approved_at && <div className="text-xs text-slate-500">{dateTime(b.approved_at)}</div>}</td>
                  <td className={table.td}>{s.isOwner && b.status === "draft" && its.length > 0 && <ActionForm action={approveBatch.bind(null, b.id)} submit="Approve run" />}</td>
                </tr>);
              return [head, ...its.map((i) => {
                const t = (transfers ?? []).find((x) => x.item_id === i.id);
                const h = holds[payees.findIndex((p) => p.kind === i.payee_kind && p.id === i.payee_id)] ?? [];
                return (
                  <tr key={`i${i.id}`}>
                    <td className={table.td}></td>
                    <td className={table.td}>{name(i.payee_kind, i.payee_id)}{h.length > 0 && (!t || t.outcome === "failed") && <div className="text-xs text-amber-700">Hold: {h.join(", ")}</div>}</td>
                    <td className={table.tdRight}>{money(i.amount)}</td>
                    <td className={table.td}>{t ? <><Badge tone={t.outcome === "confirmed" ? "green" : t.outcome === "failed" ? "red" : "amber"}>{t.outcome}</Badge><div className="font-mono text-xs">{t.reference}</div>{t.attempt > 1 && <div className="text-xs text-slate-500">Attempt {t.attempt}</div>}</> : <Badge>not released</Badge>}</td>
                    <td className={table.td}>{s.isOwner && (t && t.outcome !== "failed"
                      ? (t.outcome === "pending" && <ActionForm action={recordOutcome.bind(null, t.reference)} inline submit="Record">
                          <select name="outcome" aria-label="Outcome" className={input + " w-44"}><option value="confirmed">Confirmed</option><option value="failed">Failed</option><option value="unknown">Unknown</option></select></ActionForm>)
                      : b.status === "approved" && <ActionForm action={releaseItem.bind(null, i.id)} submit={t ? "Send again (simulated)" : "Release (simulated)"} variant="secondary" />)}</td>
                  </tr>);
              })];
            })}</tbody>
          </table>
        )}
      </Card>

      {!!ended?.length && <Card title="After a partnership ended" description="Residuals received for months after the end date. Nothing is paid until the owner decides each month, with the agreement it rests on." className="mt-6" padded={false}><DataTable head={["Payee", "Earned month", ">Amount", "Decision", ""]} rowKeys={ended.map((r) => r.id)} rows={ended.map((r) => [name(r.payee_kind, r.payee_id), <div key="m">{periodLabel(r.earned_period)}<Muted>Received {dateOnly(r.received_on)}</Muted></div>, money(r.amount), <div key="d"><Badge tone={r.decision === "pay" ? "green" : r.decision === "do_not_pay" ? "red" : "amber"}>{{ pay: "pay", do_not_pay: "do not pay", pending: "waiting" }[r.decision as string] ?? r.decision}</Badge>{r.reason && <Muted>{r.reason} ({r.evidence})</Muted>}</div>, s.isOwner ? <details key="f"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Decide</summary><ActionForm action={decideTermination.bind(null, r.id)} submit="Save" variant="secondary" className="mt-2"><Select name="decision" ariaLabel="Decision" options={[["pay", "Pay"], ["do_not_pay", "Do not pay"], ["pending", "Keep waiting"]]} defaultValue={r.decision} /><Field label="Reason" name="reason" required minLength={5} defaultValue={r.reason ?? ""} /><Field label="Agreement or evidence" name="evidence" required minLength={3} defaultValue={r.evidence ?? ""} /><Field label="Applies from" type="date" name="effective_on" defaultValue={r.effective_on ?? ""} /></ActionForm></details> : null])} /></Card>}

      <h2 className="mb-3 mt-8 text-sm font-semibold text-slate-900">Payee documents &amp; bank details</h2>
      <div className="grid gap-4 lg:grid-cols-2">
        {payees.map((p, idx) => {
          const pd = (docs ?? []).filter((d) => d.payee_kind === p.kind && d.payee_id === p.id);
          const pb = (banks ?? []).filter((b) => b.payee_kind === p.kind && b.payee_id === p.id);
          const h = holds[idx] ?? [];
          return (
            <Card key={`${p.kind}${p.id}`} title={<span className="flex items-center gap-2">{p.name}<Badge tone={h.length ? "amber" : "green"}>{h.length ? "on hold" : "cleared"}</Badge></span>} description={h.join(" · ") || "All documents and bank details verified"}>
              <ul className="space-y-1 text-sm">
                {DOCS.map(([t, l]) => {
                  const d = pd.find((x) => x.doc_type === t), need = rule(p.kind, p.id, t), exc = (excs ?? []).find((x) => x.payee_kind === p.kind && x.payee_id === p.id && x.doc_type === t);
                  if (need?.hidden && !d) return null;
                  return (
                    <li key={t} className="flex flex-wrap items-center gap-2">
                      <span className="w-32">{l}</span>
                      {d ? <Badge tone={d.status === "verified" ? "green" : d.status === "rejected" ? "red" : "amber"}>{d.status}</Badge> : <Badge>{need && need.setting !== "required" ? need.setting.replace("_", " ") : "missing"}</Badge>}
                      {exc && <span className="flex items-center gap-1 text-xs text-violet-700">exception until {dateOnly(exc.expires_on)}{s.isOwner && <ActionForm action={revokeException.bind(null, exc.id)} submit="End" variant="ghost" inline />}</span>}
                      {d?.file_name && <span className="text-xs text-slate-500">{d.file_name}</span>}
                      {s.isOwner && d?.status === "pending" && (
                        <ActionForm action={verifyDocument.bind(null, d.id)} inline submit={null}>
                          <button name="decision" value="verify" className="text-xs font-medium text-emerald-700">Verify</button>
                          <button name="decision" value="reject" className="text-xs font-medium text-rose-700">Reject</button>
                          <input name="note" placeholder="note" className={input + " h-7 w-28 py-0 text-xs"} />
                        </ActionForm>)}
                    </li>);
                })}
              </ul>
              <details className="mt-3"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Record a document</summary>
                <ActionForm action={recordDocument.bind(null, p.kind, p.id)} inline submit="Record" variant="secondary" className="mt-2">
                  <select name="doc_type" aria-label="Document" className={input + " w-40"}>{DOCS.map(([t, l]) => <option key={t} value={t}>{l}</option>)}</select>
                  <input name="file_name" required aria-label="File name or reference" placeholder="File name / reference" className={input + " w-48"} />
                </ActionForm>
              </details>
              <div className="mt-4 text-xs font-semibold uppercase tracking-wide text-slate-500">Bank</div>
              <ul className="mt-1 space-y-1 text-sm">{pb.map((b) => (
                <li key={b.id} className="flex flex-wrap items-center gap-2">{b.bank_name} ••{b.account_last4}<Badge tone={b.status === "verified" ? "green" : b.status === "pending" ? "amber" : "gray"}>{b.status}</Badge>
                  {b.verification_method && <span className="text-xs text-slate-500">{b.verification_method}</span>}
                  {s.isOwner && b.status === "pending" && (
                    <ActionForm action={verifyBank.bind(null, b.id)} inline submit={null}>
                      <input name="method" required placeholder="How verified (e.g. call-back to number on file)" className={input + " h-7 w-64 py-0 text-xs"} />
                      <button name="decision" value="verify" className="text-xs font-medium text-emerald-700">Verify</button>
                      <button name="decision" value="reject" className="text-xs font-medium text-rose-700">Reject</button>
                    </ActionForm>)}
                </li>))}{!pb.length && <li className="text-slate-500">None</li>}</ul>
              <details className="mt-2"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Enter bank change</summary>
                <ActionForm action={enterBank.bind(null, p.kind, p.id)} submit="Save" variant="secondary" className="mt-2">
                  <div className="grid gap-2 sm:grid-cols-3"><Field label="Bank" name="bank_name" required /><Field label="Last 4" name="last4" required maxLength={4} inputMode="numeric" /><Field label="Account holder" name="holder" /><Field label="Kind"><Select name="account_type" options={["checking", "savings", "general_ledger"]} defaultValue="checking" /></Field><Field label="Where the details are kept" name="external_ref" /><Field label="Takes effect" type="date" name="effective_on" /></div>
                </ActionForm>
              </details>
              {s.isOwner && <details className="mt-2"><summary className="cursor-pointer text-xs font-medium text-slate-600">Document rules and exceptions</summary>
                <ActionForm action={setRequirement.bind(null, p.kind, p.id)} submit="Save rule" variant="secondary" className="mt-3"><div className="grid gap-2 sm:grid-cols-3"><Field label="Document"><Select name="doc_type" options={DOCS} /></Field><Field label="Rule"><Select name="setting" options={[["required", "Required"], ["optional", "Optional"], ["not_applicable", "Does not apply"]]} /></Field><Field label="Reason" name="reason" required minLength={3} /></div><Check name="hidden">Leave it off this payee&apos;s list</Check></ActionForm>
                <ActionForm action={grantException.bind(null, p.kind, p.id)} submit="Allow for now" variant="secondary" className="mt-4 border-t border-slate-100 pt-3"><div className="grid gap-2 sm:grid-cols-2"><Field label="Missing document"><Select name="doc_type" options={[["id", "Photo ID"], ["w9", "W-9"]]} /></Field><Field label="Until (90 days at most)" type="date" name="expires_on" required min={today(1)} max={today(90)} /><Field label="Reason" name="reason" required minLength={5} /><Field label="Evidence" name="evidence" required minLength={3} /></div></ActionForm></details>}
            </Card>);
        })}
      </div>
    </>
  );
}
