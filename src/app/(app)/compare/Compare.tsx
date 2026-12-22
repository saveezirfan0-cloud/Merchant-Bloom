"use client";
import { useState, useTransition } from "react";
import { compare, type Band, type Schedule, type Volumes } from "@/lib/compare";
import { Alert, Card, button, input, label } from "@/components/ui";
import { money } from "@/lib/format";
import { toNumber } from "@/lib/number";
import { saveComparison } from "./actions";

const blank = (name: string): Schedule => ({ name, pct: null, per_item: null, monthly: null, return_fee: null, returns_apply: true, tier_mode: "none", bands: [], company_share: 100 });
const num = (v: string) => toNumber(v.replace(/%/g, ""));
const bandText = (b: Band[]) => b.map((x) => `${x.upto ?? "+"}:${x.rate}`).join(", ");
export function readBands(t: string): Band[] {
  return t.split(",").map((p) => /^\s*(\+|[\d.]+)\s*:\s*([\d.]+)\s*$/.exec(p)).filter((m): m is RegExpExecArray => Boolean(m)).map((m) => ({ upto: m[1] === "+" ? null : Number(m[1]), rate: Number(m[2]) }));
}
/** Text box that keeps what was typed ("0.") while passing on the number. Something that is not a number counts as missing. */
function Num({ title, value, onChange, hint }: { title: string; value: number | null; onChange: (n: number | null) => void; hint?: string }) {
  const [t, setT] = useState(value === null ? "" : String(value)); const bad = t.trim() !== "" && num(t) === null;
  return <label className="block"><span className={label}>{title}</span><input inputMode="decimal" value={t} onChange={(e) => { setT(e.target.value); onChange(num(e.target.value)); }} aria-invalid={bad} className={input} />{bad && <span className="text-xs text-rose-700">Not a number</span>}{hint && <span className="text-xs text-slate-500">{hint}</span>}</label>;
}

export function Compare({ start }: { start?: { name: string; schedules: Schedule[]; volumes: Volumes } }) {
  const [list, setList] = useState<Schedule[]>(start?.schedules ?? [blank("Schedule A"), blank("Schedule B")]);
  const [v, setV] = useState<Volumes>(start?.volumes ?? { volume: 100000, items: 1000, returns: 0, revenue: 0 });
  const [name, setName] = useState(start?.name ?? ""); const [msg, setMsg] = useState<{ error?: string; ok?: string }>({}); const [saving, go] = useTransition();
  const set = (i: number, p: Partial<Schedule>) => setList((l) => l.map((s, j) => (j === i ? { ...s, ...p } : s)));
  const r = compare(list, v);
  return (
    <div className="space-y-6">
      <Card title="One month of processing"><div className="grid grid-cols-2 gap-3 sm:grid-cols-4">{([["volume", "Volume ($)"], ["items", "Items"], ["returns", "Returns"], ["revenue", "Collected from the merchant ($)"]] as const).map(([k, l]) => <Num key={k} title={l} value={v[k]} onChange={(n) => setV((x) => ({ ...x, [k]: n ?? 0 }))} />)}</div></Card>
      <div className="grid gap-6 md:grid-cols-2 xl:grid-cols-3">{list.map((s, i) => { const o = r.outcomes[i]; return (
        <Card key={i} title={<input value={s.name} onChange={(e) => set(i, { name: e.target.value })} aria-label="Schedule name" className="w-full bg-transparent font-semibold outline-none" />} action={list.length > 2 ? <button type="button" className={button("ghost", "px-2 py-1 text-xs")} onClick={() => setList((l) => l.filter((_, j) => j !== i))}>Remove</button> : undefined}>
          <div className="grid grid-cols-2 gap-3">
            <Num title="% of volume" value={s.pct} onChange={(n) => set(i, { pct: n })} /><Num title="$ per item" value={s.per_item} onChange={(n) => set(i, { per_item: n })} /><Num title="$ per month" value={s.monthly} onChange={(n) => set(i, { monthly: n })} />
            <p className="col-span-2 text-xs text-slate-500">Type 0 where there is no fee. A blank counts as missing.</p><Num title="$ per return" value={s.return_fee} onChange={(n) => set(i, { return_fee: n })} hint="Blank = not in the schedule" /><Num title="Company share %" value={s.company_share} onChange={(n) => set(i, { company_share: n })} />
            <label className="flex items-center gap-2 self-end pb-2 text-sm"><input type="checkbox" checked={s.returns_apply} onChange={(e) => set(i, { returns_apply: e.target.checked })} />Returns are billed</label>
            <label className="col-span-2 block"><span className={label}>Item tiers</span><select value={s.tier_mode} onChange={(e) => set(i, { tier_mode: e.target.value as Schedule["tier_mode"] })} className={input}><option value="none">No tiers</option><option value="marginal">Marginal: each band at its own rate</option><option value="all_volume">All volume: one rate for every item</option><option value="unconfirmed">Tiered, method not confirmed</option></select></label>
            {s.tier_mode !== "none" && <label className="col-span-2 block"><span className={label}>Bands</span><input defaultValue={bandText(s.bands)} onChange={(e) => set(i, { bands: readBands(e.target.value) })} placeholder="1000:0.30, 5000:0.25, +:0.20" className={input} /><span className="text-xs text-slate-500">Up to:rate, last one +</span></label>}
          </div>
          <div className="mt-4 border-t border-slate-100 pt-3 text-sm">
            {o.lines.map((l, j) => <div key={j} className="flex justify-between text-slate-600"><span>{l.label}</span><span className="tabular-nums">{money(l.amount)}</span></div>)}
            {o.cost === null ? <div className="mt-2"><Alert tone="amber" title="Not complete">{o.missing.join("; ")}</Alert></div> : <><div className="mt-1 flex justify-between font-medium"><span>Cost</span><span className="tabular-nums">{money(o.cost)}</span></div><div className="flex justify-between font-semibold text-emerald-800"><span>Company residual</span><span className="tabular-nums" data-company>{money(o.company)}</span></div></>}
          </div>
        </Card>); })}</div>
      {list.length < 6 && <button type="button" className={button("secondary")} onClick={() => setList((l) => [...l, blank(`Schedule ${String.fromCharCode(65 + l.length)}`)])}>Add a schedule</button>}
      <div data-winner>{list.every((s) => s.pct === null && s.per_item === null && s.monthly === null) ? <Alert tone="blue" title="Enter the terms of each schedule">The result appears here.</Alert> : !r.complete ? <Alert tone="amber" title="No winner yet">A result is shown only when every schedule has what it needs.</Alert> : r.winner ? <Alert tone="green" title={`${r.winner} leads by ${money(r.lead)} a month`}>For the numbers above. Nothing changes in the CRM.</Alert> : <Alert tone="blue" title="They come out the same">For the numbers above.</Alert>}</div>
      <div className="flex flex-wrap items-end gap-2"><label><span className={label}>Save as</span><input value={name} onChange={(e) => setName(e.target.value)} className={input + " w-64"} /></label><button type="button" disabled={saving} className={button("primary")} onClick={() => go(async () => setMsg(await saveComparison(name, list, v).catch(() => ({ error: "You are offline. The figures above still work; save when you are back online." }))))}>{saving ? "Saving…" : "Save comparison"}</button>{msg.error && <span className="text-sm text-rose-600">{msg.error}</span>}{msg.ok && <span className="text-sm text-emerald-700">{msg.ok}</span>}</div>
    </div>
  );
}
