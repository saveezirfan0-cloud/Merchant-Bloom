"use client";
import Link from "next/link";
import { useActionState } from "react";
import type { FormState } from "./actions";
import type { IsoPartner, Merchant } from "@/lib/types";
import { Alert, button, input, label } from "@/components/ui";

type Action = (prev: FormState, fd: FormData) => Promise<FormState>;

export function MerchantForm({ action, merchant, partners, cancelHref }: {
  action: Action; merchant?: Merchant; partners: IsoPartner[]; cancelHref: string;
}) {
  const [state, formAction, pending] = useActionState<FormState, FormData>(action, {});
  const fe = state.fieldErrors ?? {};
  const field = (name: keyof Merchant, text: string, opts: { type?: string; required?: boolean; placeholder?: string; span?: boolean } = {}) => (
    <div className={opts.span ? "sm:col-span-2" : ""}>
      <label htmlFor={name} className={label}>{text}{opts.required && " *"}</label>
      <input id={name} name={name} type={opts.type ?? "text"} required={opts.required} placeholder={opts.placeholder}
        defaultValue={(merchant?.[name] as string | number | null | undefined) ?? ""} className={input} aria-invalid={!!fe[name]} />
      {fe[name] && <p className="mt-1 text-xs text-rose-600">{fe[name]}</p>}
    </div>
  );

  return (
    <form action={formAction} className="space-y-6">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      <fieldset className="grid gap-4 sm:grid-cols-2">
        <legend className="mb-3 text-sm font-semibold text-slate-900">Merchant</legend>
        {field("mid", "MID", { required: true, placeholder: "e.g. 841000012345" })}
        {field("dba_name", "DBA name", { required: true })}
        {field("legal_name", "Legal name")}
        {field("processor", "Processor", { placeholder: "e.g. Northline Processing" })}
        <div>
          <label htmlFor="status" className={label}>Status *</label>
          <select id="status" name="status" defaultValue={merchant?.status ?? "active"} className={input}>
            {["pending", "active", "inactive", "closed"].map((s) => <option key={s} value={s}>{s[0].toUpperCase() + s.slice(1)}</option>)}
          </select>
        </div>
        {field("opened_on", "Opened on", { type: "date" })}
      </fieldset>

      <fieldset className="grid gap-4 sm:grid-cols-2">
        <legend className="mb-3 text-sm font-semibold text-slate-900">ISO partner & split</legend>
        <div>
          <label htmlFor="iso_partner_id" className={label}>ISO partner</label>
          <select id="iso_partner_id" name="iso_partner_id" defaultValue={merchant?.iso_partner_id ?? ""} className={input}>
            <option value="">— Unassigned (staff only) —</option>
            {partners.map((p) => <option key={p.id} value={p.id}>{p.name} ({p.default_split_pct}% default)</option>)}
          </select>
          <p className="mt-1 text-xs text-slate-500">Only this partner&apos;s users will be able to see this merchant.</p>
        </div>
        <div>
          <label htmlFor="split_pct_override" className={label}>Split override %</label>
          <input id="split_pct_override" name="split_pct_override" type="number" step="0.01" min="0" max="100"
            defaultValue={merchant?.split_pct_override ?? ""} placeholder="Use partner default" className={input} />
          {fe.split_pct_override && <p className="mt-1 text-xs text-rose-600">{fe.split_pct_override}</p>}
          <p className="mt-1 text-xs text-slate-500">Applies to future imports. Past months keep the split they were imported with.</p>
        </div>
      </fieldset>

      <fieldset className="grid gap-4 sm:grid-cols-2">
        <legend className="mb-3 text-sm font-semibold text-slate-900">Contact</legend>
        {field("contact_name", "Contact name")}
        {field("contact_email", "Contact email", { type: "email" })}
        {field("contact_phone", "Phone")}
        <div className="grid grid-cols-2 gap-4">{field("city", "City")}{field("state", "State")}</div>
        <div className="sm:col-span-2">
          <label htmlFor="notes" className={label}>Notes</label>
          <textarea id="notes" name="notes" rows={3} defaultValue={merchant?.notes ?? ""} className={input} />
        </div>
      </fieldset>

      <div className="flex gap-2 border-t border-slate-100 pt-5">
        <button type="submit" disabled={pending} className={button("primary")}>{pending ? "Saving…" : merchant ? "Save changes" : "Create merchant"}</button>
        <Link href={cancelHref} className={button("secondary")}>Cancel</Link>
      </div>
    </form>
  );
}
