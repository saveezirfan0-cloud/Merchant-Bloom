import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Badge, Card, EmptyState, PageHeader, input, label, table } from "@/components/ui";
import { dateOnly, dateTime, money, pct } from "@/lib/format";
import { team } from "@/lib/people";
import { createRule, endRule, previewRule } from "./actions";

export const metadata: Metadata = { title: "Split rules" };

function StepRows({ payees }: { payees: { value: string; label: string }[] }) {
  return (
    <div className="space-y-2">
      {[1, 2, 3, 4].map((i) => (
        <div key={i} className="grid grid-cols-[1fr_4.5rem_9.5rem] gap-2">
          <select name={`payee_${i}`} aria-label={`Step ${i}: who is paid`} className={input} defaultValue=""><option value="">{i === 1 ? "Step 1 payee…" : `Step ${i} (optional)`}</option>{payees.map((p) => <option key={p.value} value={p.value}>{p.label}</option>)}</select>
          <input name={`pct_${i}`} placeholder="% or $" aria-label={`Step ${i} percentage or dollars per item`} inputMode="decimal" className={input} />
          <select name={`basis_${i}`} aria-label={`Step ${i}: calculated on`} className={input}><option value="remainder">of remainder</option><option value="original">of original</option><option value="after_fixed">of amount after fixed</option><option value="per_item">$ per item</option></select>
        </div>
      ))}
    </div>
  );
}

export default async function RulesPage() {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data: rules }, { data: steps }, { data: merchants }, { data: partners }, { data: refs }] = await Promise.all([
    supabase.from("split_rules").select("*").order("effective_from", { ascending: false }),
    supabase.from("split_rule_steps").select("*").order("seq"),
    supabase.from("merchants").select("id, mid, dba_name").order("dba_name").limit(5000),
    supabase.from("iso_partners").select("id, name").order("name"),
    supabase.from("referral_partners").select("id, name").order("name"),
  ]);
  const people = await team();
  const payees = [
    ...(partners ?? []).map((p) => ({ value: `iso:${p.id}`, label: `ISO · ${p.name}` })),
    ...(refs ?? []).map((p) => ({ value: `referral:${p.id}`, label: `Referral · ${p.name}` })),
    ...people.options.map(([id, name]) => ({ value: `staff:${id}`, label: `Staff commission · ${name}` })),
    ...people.options.map(([id, name]) => ({ value: `referrer:${id}`, label: `Staff as referrer · ${name}` })),
  ];
  const BASIS: Record<string, string> = { remainder: "remainder", original: "original", after_fixed: "the amount after the fixed payment" };
  const payeeName = (kind: string, id: string) => payees.find((p) => p.value === `${kind}:${id}`)?.label ?? id.slice(0, 8);
  const scopeName = (r: { merchant_id: string | null; iso_partner_id: string | null }) =>
    r.merchant_id ? (merchants ?? []).find((m) => m.id === r.merchant_id)?.dba_name ?? "Account" : `All accounts of ${(partners ?? []).find((p) => p.id === r.iso_partner_id)?.name ?? "partner"}`;

  return (
    <>
      <PageHeader title="Split rules" description="Dated, ordered steps kept as data — no code change for a new deal. Each step takes a share of what is left (remainder) or of the original amount; the house keeps the rest. A loss never reduces staff pay. When a rule changes mid-month, lines with an earning date use the rule of that day; lines without one are held unless the rule says otherwise. Paying out more than 100% needs an owner reason." />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className="lg:col-span-2">
          {!rules?.length ? <EmptyState title="No split rules">Accounts without a rule use the partner&apos;s split.</EmptyState> : (
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>Rule</th><th className={table.th}>Steps</th><th className={table.th}>Dates</th><th className={table.th}><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{rules.map((r) => (
                <tr key={r.id} className="align-top">
                  <td className={table.td}><div className="font-medium">{r.name}</div><div className="text-xs text-slate-500">{scopeName(r)}</div>
                    {!r.active && <Badge>off</Badge>}{r.over_allocation_reason && <Badge tone="amber">over-allocation allowed</Badge>}</td>
                  <td className={table.td}><ol className="space-y-0.5 text-xs">{(steps ?? []).filter((x) => x.rule_id === r.id).map((x) => (
                    <li key={x.id}>{x.seq}. {x.basis === "per_item" ? `${money(x.rate)} per item` : `${pct(x.pct)} of ${BASIS[x.basis] ?? x.basis}`} → {payeeName(x.as_referrer ? "referrer" : x.payee_kind, x.payee_id)}{x.ends_at ? ` (ended ${dateTime(x.ends_at)})` : ""}</li>))}</ol></td>
                  <td className={table.td}>{dateOnly(r.effective_from)} – {r.effective_to ? dateOnly(r.effective_to) : "open"}<div className="text-xs text-slate-500">partial month: {r.partial_month === "hold" ? "hold" : "whole month"}</div></td>
                  <td className={table.td}>{s.isOwner && r.active && (
                    <ActionForm action={endRule.bind(null, r.id)} inline submit="End" variant="secondary"><input type="date" name="effective_to" aria-label="Last day" className={input + " w-36"} /></ActionForm>)}</td>
                </tr>))}
              </tbody>
            </table>
          )}
        </Card>
        <div className="space-y-6">
          <Card title="Preview" description="Try steps on any amount. Nothing is posted.">
            <ActionForm action={previewRule} submit="Preview" resetOnOk={false}>
              <div><label className="block"><span className={label}>Amount</span><input name="amount" defaultValue="1000" className={input} /></label></div>
              <div><label className="block"><span className={label}>Items (for $ per item steps)</span><input name="items" defaultValue="0" inputMode="numeric" className={input} /></label></div>
              <div><label className="block"><span className={label}>Existing rule</span><select name="rule_id" className={input}><option value="">— use the steps below —</option>{(rules ?? []).map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}</select></label></div>
              <StepRows payees={payees} />
            </ActionForm>
          </Card>
          {s.isOwner && (
            <Card title="New rule">
              <ActionForm action={createRule} submit="Save rule">
                <div><label className="block"><span className={label}>Name</span><input name="name" className={input} /></label></div>
                <div><label className="block"><span className={label}>Applies to</span>
                  <select name="scope" className={input} defaultValue=""><option value="" disabled>Choose…</option>
                    <optgroup label="ISO partner (all its accounts)">{(partners ?? []).map((p) => <option key={p.id} value={`iso:${p.id}`}>{p.name}</option>)}</optgroup>
                    <optgroup label="One account">{(merchants ?? []).map((m) => <option key={m.id} value={`merchant:${m.id}`}>{m.mid} — {m.dba_name}</option>)}</optgroup>
                  </select></label></div>
                <div className="grid grid-cols-2 gap-2">
                  <div><label className="block"><span className={label}>From</span><input type="date" name="effective_from" required className={input} /></label></div>
                  <div><label className="block"><span className={label}>To</span><input type="date" name="effective_to" className={input} /></label></div>
                </div>
                <div><label className="block"><span className={label}>Partial month</span><select name="partial_month" className={input}><option value="hold">Hold for review (default)</option><option value="whole_month">Apply to the whole month</option></select></label></div>
                <StepRows payees={payees} />
                <div><label className="block"><span className={label}>Over-allocation reason</span><input name="over_allocation_reason" placeholder="Only if steps exceed 100%" className={input} /></label></div>
              </ActionForm>
            </Card>
          )}
        </div>
      </div>
    </>
  );
}
