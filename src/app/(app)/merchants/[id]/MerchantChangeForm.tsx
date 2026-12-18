"use client";
import { useActionState } from "react";
import { Alert, button, input, label } from "@/components/ui";
import type { IsoPartner } from "@/lib/types";
import type { ChangeState } from "../actions";

export function MerchantChangeForm({ action, partners, currentIso, currentSplit }: {
  action: (p: ChangeState, fd: FormData) => Promise<ChangeState>;
  partners: IsoPartner[]; currentIso: string | null; currentSplit: number | null;
}) {
  const [state, formAction, pending] = useActionState<ChangeState, FormData>(action, {});
  if (state.ok) return <Alert tone="green">{state.ok}</Alert>;
  return (
    <form action={formAction} className="space-y-3 text-sm">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      <label className="flex items-center gap-2 font-medium text-slate-700">
        <input type="checkbox" name="change_iso" className="rounded border-slate-300" /> Move to another ISO partner
      </label>
      <select name="iso_partner_id" defaultValue={currentIso ?? ""} className={input} aria-label="New ISO partner">
        <option value="">Unassigned</option>
        {partners.map((p) => <option key={p.id} value={p.id}>{p.name} ({p.default_split_pct}% default)</option>)}
      </select>
      <label className="flex items-center gap-2 font-medium text-slate-700">
        <input type="checkbox" name="change_split" className="rounded border-slate-300" /> Change the split override
      </label>
      <input name="split_pct_override" type="number" step="0.01" min="0" max="100" defaultValue={currentSplit ?? ""}
        placeholder="Blank = partner default" className={input} aria-label="New split %" />
      <div><label htmlFor="mreason" className={label}>Reason</label>
        <textarea id="mreason" name="reason" rows={2} required minLength={3} maxLength={1000} placeholder="e.g. Partner agreement amended 12/15" className={input} /></div>
      <button disabled={pending} className={button("primary", "w-full")}>{pending ? "Sending…" : "Send for owner approval"}</button>
      <p className="text-xs text-slate-500">Applies to future imports once approved. Past months keep the split they were imported with.</p>
    </form>
  );
}
