"use client";
import Link from "next/link";
import { useActionState } from "react";
import type { FormState } from "./actions";
import type { IsoPartner, Merchant } from "@/lib/types";
import { Alert, button, input, label } from "@/components/ui";

type Action = (prev: FormState, fd: FormData) => Promise<FormState>;

type Opt = { id: string; name: string };

export function MerchantForm({ action, merchant, partners, cancelHref, notes = "", canAssign = true, canSetSplit = canAssign,
  processors = [], people = [], canHouseApprove = false, canRestrict = false }: {
  action: Action; merchant?: Merchant; partners: IsoPartner[]; cancelHref: string;
  /** Processors from the registry (the merchant stores the name; the database links the record). */
  processors?: Opt[];
  /** Staff and owners who can be assigned the account. */
  people?: Opt[];
  canHouseApprove?: boolean;
  canRestrict?: boolean;
  /** Internal staff notes (stored separately; never visible to ISO users). */
  notes?: string;
  /** Only the owner may change an existing merchant's ISO or split. */
  canAssign?: boolean;
  /** Only the owner may set a split override (staff propose it instead). */
  canSetSplit?: boolean;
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
        <div>
          <label htmlFor="processor" className={label}>Processor</label>
          <select id="processor" name="processor" defaultValue={merchant?.processor ?? ""} className={input}>
            <option value="">—</option>
            {processors.map((p) => <option key={p.id} value={p.name}>{p.name}</option>)}
            {merchant?.processor && !processors.some((p) => p.name === merchant.processor) && <option value={merchant.processor}>{merchant.processor}</option>}
          </select>
          {fe.processor && <p className="mt-1 text-xs text-rose-600">{fe.processor}</p>}
        </div>
        {field("location_name", "Location", { placeholder: "e.g. Downtown" })}
        <div>
          <label htmlFor="status" className={label}>Status *</label>
          <select id="status" name="status" defaultValue={merchant?.status ?? "active"} className={input}>
            {(merchant ? [...new Set([merchant.status, ...(["pending", "active"].includes(merchant.status) ? ["pending", "active"] : [])])] : ["pending", "active"]).map((s) => <option key={s} value={s}>{s[0].toUpperCase() + s.slice(1)}</option>)}
          </select>
          {merchant && <p className="mt-1 text-xs text-slate-500">Suspend, close or reopen the account on its page, with a date and a reason.</p>}
        </div>
        {field("opened_on", "Opened on", { type: "date" })}
      </fieldset>

      <fieldset className="grid gap-4 sm:grid-cols-2">
        <legend className="mb-3 text-sm font-semibold text-slate-900">ISO partner & split</legend>
        <div>
          <label htmlFor="iso_partner_id" className={label}>ISO partner</label>
          <select id="iso_partner_id" name="iso_partner_id" defaultValue={merchant?.iso_partner_id ?? ""} className={input} disabled={!canAssign}>
            <option value="">— Unassigned (staff only) —</option>
            {partners.map((p) => <option key={p.id} value={p.id}>{p.name} ({p.default_split_pct}% default)</option>)}
          </select>
          <p className="mt-1 text-xs text-slate-500">{canAssign
            ? <>Only this partner&apos;s users will be able to see this merchant.</>
            : <>Only the owner can move a merchant to another ISO. Use &ldquo;Propose ISO / split change&rdquo; on the merchant page.</>}</p>
        </div>
        <div>
          <label htmlFor="split_pct_override" className={label}>Split override %</label>
          <input id="split_pct_override" name="split_pct_override" type="number" step="0.01" min="0" max="100"
            defaultValue={merchant?.split_pct_override ?? ""} placeholder="Use partner default" className={input} disabled={!canSetSplit} />
          {fe.split_pct_override && <p className="mt-1 text-xs text-rose-600">{fe.split_pct_override}</p>}
          <p className="mt-1 text-xs text-slate-500">{canSetSplit
            ? <>Applies to future imports. Past months keep the split they were imported with.</>
            : <>Owner only. Staff propose split changes for owner approval.</>}</p>
        </div>
      </fieldset>

      <fieldset className="grid gap-4 sm:grid-cols-2">
        <legend className="mb-3 text-sm font-semibold text-slate-900">Account work</legend>
        <div>
          <label htmlFor="assigned_to" className={label}>Assigned to</label>
          <select id="assigned_to" name="assigned_to" defaultValue={merchant?.assigned_to ?? ""} className={input}>
            <option value="">— Nobody —</option>
            {people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select>
        </div>
        {canHouseApprove && (
          <div>
            <label htmlFor="originated_by" className={label}>Brought in by (employee)</label>
            <select id="originated_by" name="originated_by" defaultValue={merchant?.originated_by ?? ""} className={input}>
              <option value="">— Not an employee —</option>
              {people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
            <p className="mt-1 text-xs text-slate-500">In a fixed-payout program they are paid as the referrer, on the terms in the split rule.</p>
          </div>
        )}
        {field("source", "Source", { placeholder: "e.g. referral, web, event" })}
        {field("documents_due", "Documents due", { placeholder: "e.g. voided check, bank letter" })}
        {field("last_contact_at", "Last contact", { type: "date" })}
        {field("next_action", "Next action")}
        {field("next_action_due", "Next action due", { type: "date" })}
        <input type="hidden" name="flags_present" value="1" />
        <label className="flex items-start gap-2 text-sm text-slate-700">
          <input type="checkbox" name="house_approved" defaultChecked={merchant?.house_approved ?? false} disabled={!canHouseApprove} className="mt-0.5 rounded border-slate-300" />
          <span>House account approved<span className="block text-xs text-slate-500">No partner on purpose: residuals stay with the house instead of being held. Owner only.</span></span>
        </label>
        {canRestrict && (
          <label className="flex items-start gap-2 text-sm text-slate-700">
            <input type="checkbox" name="restricted" defaultChecked={merchant?.restricted ?? false} className="mt-0.5 rounded border-slate-300" />
            <span>Restricted<span className="block text-xs text-slate-500">Visible only to the designated owner.</span></span>
          </label>
        )}
      </fieldset>

      <fieldset className="grid gap-4 sm:grid-cols-2">
        <legend className="mb-3 text-sm font-semibold text-slate-900">Contact</legend>
        {field("contact_name", "Contact name")}
        {field("contact_email", "Contact email", { type: "email" })}
        {field("contact_phone", "Phone")}
        <div className="grid grid-cols-2 gap-4">{field("city", "City")}{field("state", "State")}</div>
        <div className="sm:col-span-2">
          <label htmlFor="notes" className={label}>Internal notes</label>
          <textarea id="notes" name="notes" rows={3} maxLength={4000} defaultValue={notes} className={input} />
          <p className="mt-1 text-xs text-slate-500">Staff only. ISO partners never see these notes.</p>
        </div>
      </fieldset>

      <div className="flex gap-2 border-t border-slate-100 pt-5">
        <button type="submit" disabled={pending} className={button("primary")}>{pending ? "Saving…" : merchant ? "Save changes" : "Create merchant"}</button>
        <Link href={cancelHref} className={button("secondary")}>Cancel</Link>
      </div>
    </form>
  );
}
