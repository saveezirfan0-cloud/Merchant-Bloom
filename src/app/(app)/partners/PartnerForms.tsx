"use client";
import type { PartnerState } from "./actions";
import { Alert, button, input, label } from "@/components/ui";
import { useFormAction, whenOk } from "@/components/useFormAction";

type A = (p: PartnerState, fd: FormData) => Promise<PartnerState>;

export function NewPartnerForm({ action }: { action: A }) {
  const { state, pending, key, form } = useFormAction<PartnerState>(action, {}, whenOk);
  return (
    <form key={key} {...form} className="space-y-3">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      {state.ok && <Alert tone="green">{state.ok}</Alert>}
      <div><label className={label} htmlFor="name">Partner name</label><input id="name" name="name" required className={input} /></div>
      <div className="grid grid-cols-2 gap-3">
        <div><label className={label} htmlFor="code">Code</label><input id="code" name="code" required placeholder="DELTA" className={input + " uppercase"} /></div>
        <div><label className={label} htmlFor="default_split_pct">Default split %</label><input id="default_split_pct" name="default_split_pct" type="number" step="0.01" min="0" max="100" required defaultValue="40" className={input} /></div>
      </div>
      <div><label className={label} htmlFor="contact_name">Contact name</label><input id="contact_name" name="contact_name" className={input} /></div>
      <div><label className={label} htmlFor="contact_email">Contact email</label><input id="contact_email" name="contact_email" type="email" className={input} /></div>
      <button disabled={pending} className={button("primary", "w-full")}>{pending ? "Creating…" : "Create partner"}</button>
    </form>
  );
}

export function SplitForm({ action, value }: { action: A; value: number }) {
  const { state, pending, form } = useFormAction<PartnerState>(action, {});
  return (
    <form {...form} className="flex items-center justify-end gap-2">
      <input name="default_split_pct" type="number" step="0.01" min="0" max="100" defaultValue={value} aria-label="Default split %"
        className={input + " w-24 text-right"} />
      <span className="text-sm text-slate-500">%</span>
      <button disabled={pending} className={button("secondary", "px-2.5 py-1.5 text-xs")}>{pending ? "…" : "Save"}</button>
      {state.ok && <span className="text-xs text-emerald-700">✓</span>}
      {state.error && <span className="text-xs text-rose-600">{state.error}</span>}
    </form>
  );
}
