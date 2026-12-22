"use client";
import { useState } from "react";
import type { UserState } from "./actions";
import type { IsoPartner, Profile } from "@/lib/types";
import { Alert, button, input, label } from "@/components/ui";
import { useFormAction, whenOk } from "@/components/useFormAction";

type A = (p: UserState, fd: FormData) => Promise<UserState>;
type Ref = { id: string; name: string };
const LINKED = ["iso", "referral", "merchant"];

export function NewUserForm({ action, partners, referrals, merchants, enabled }: { action: A; partners: IsoPartner[]; referrals: Ref[]; merchants: Ref[]; enabled: boolean }) {
  const { state, pending, key, form } = useFormAction<UserState>(action, {}, whenOk);
  const [role, setRole] = useState("iso");
  return (
    <form key={key} {...form} className="space-y-3">
      {!enabled && <Alert tone="amber">Set <code>SUPABASE_SERVICE_ROLE_KEY</code> on the server to create logins here.</Alert>}
      {state.error && <Alert tone="red">{state.error}</Alert>}
      {state.ok && <Alert tone="green">{state.ok}</Alert>}
      <div><label className={label} htmlFor="full_name">Full name</label><input id="full_name" name="full_name" className={input} /></div>
      <div><label className={label} htmlFor="email">Email</label><input id="email" name="email" type="email" required className={input} /></div>
      <div>
        <label className={label} htmlFor="role">Role</label>
        <select id="role" name="role" value={role} onChange={(e) => setRole(e.target.value)} className={input}>
          <option value="iso">ISO partner (read-only)</option><option value="referral">Referral partner</option><option value="staff">Staff editor</option><option value="cpa">Accountant (export only)</option><option value="merchant">Merchant (own account)</option><option value="owner">Owner</option>
        </select>
      </div>
      {LINKED.includes(role) && (
        <div>
          <label className={label} htmlFor="partner_id">{role === "iso" ? "ISO partner" : role === "merchant" ? "Merchant" : "Referral partner"}</label>
          <select key={role} id="partner_id" name="partner_id" required className={input}>
            <option value="">Choose…</option>
            {(role === "iso" ? partners : role === "merchant" ? merchants : referrals).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select>
        </div>
      )}
      <div><label className={label} htmlFor="password">Temporary password</label><input id="password" name="password" type="text" minLength={12} required autoComplete="off" className={input} /></div>
      <button disabled={pending || !enabled} className={button("primary", "w-full")}>{pending ? "Creating…" : "Create login"}</button>
    </form>
  );
}

export function AccessForm({ action, user, partners, referrals, merchants, isSelf }: { action: A; user: Profile; partners: IsoPartner[]; referrals: Ref[]; merchants: Ref[]; isSelf: boolean }) {
  const { state, pending, form } = useFormAction<UserState>(action, {});
  const [role, setRole] = useState(user.role ?? "iso");
  const linked = (role === "referral" ? user.referral_partner_id : role === "merchant" ? user.merchant_id : user.iso_partner_id) ?? "";
  return (
    <form {...form} className="flex flex-wrap items-center justify-end gap-2">
      <select name="role" value={role} onChange={(e) => setRole(e.target.value as typeof role)} className={input + " w-36 py-1.5"} aria-label="Role" disabled={isSelf}>
        <option value="iso">ISO partner</option><option value="referral">Referral</option><option value="staff">Staff</option><option value="cpa">Accountant</option><option value="merchant">Merchant</option><option value="owner">Owner</option>
      </select>
      {isSelf && <input type="hidden" name="role" value="owner" />}
      <select key={`${role}${linked}`} name="partner_id" defaultValue={linked} className={input + " w-48 py-1.5"} aria-label="Partner" disabled={!LINKED.includes(role)}>
        <option value="">—</option>
        {(role === "referral" ? referrals : role === "merchant" ? merchants : partners).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
      </select>
      <label className="flex items-center gap-1.5 text-xs text-slate-600">
        <input type="checkbox" name="active" defaultChecked={user.active} disabled={isSelf} className="rounded border-slate-300" /> Active
      </label>
      {isSelf && <input type="hidden" name="active" value="on" />}
      <button disabled={pending} className={button("secondary", "px-2.5 py-1.5 text-xs")}>{pending ? "…" : "Save"}</button>
      {state.ok && <span className="text-xs text-emerald-700">✓ {state.ok}</span>}
      {state.error && <span className="text-xs text-rose-600">{state.error}</span>}
    </form>
  );
}
