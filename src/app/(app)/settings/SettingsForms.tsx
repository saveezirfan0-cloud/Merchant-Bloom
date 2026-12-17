"use client";
import { useActionState } from "react";
import { Alert, button, input, label } from "@/components/ui";
import { lockPeriod, setStaffMfa, type SettingsState } from "./actions";

export function StaffMfaForm({ enabled, ownerHasMfa }: { enabled: boolean; ownerHasMfa: boolean }) {
  const [state, action, pending] = useActionState<SettingsState, FormData>(setStaffMfa, {});
  return (
    <form action={action} className="space-y-3">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      {state.ok && <Alert tone="green">{state.ok}</Alert>}
      <label className="flex items-start gap-3 text-sm text-slate-700">
        <input type="checkbox" name="require_staff_mfa" defaultChecked={enabled} className="mt-0.5 rounded border-slate-300" />
        <span>Require two-factor authentication for owner and staff accounts.
          <span className="block text-xs text-slate-500">Enforced by the database: an owner or staff session without a verified code reads and changes nothing. ISO partner logins are not affected.</span>
        </span>
      </label>
      {!ownerHasMfa && !enabled && <p className="text-xs text-amber-700">Set up two-factor on your own account first, so you can&apos;t lock yourself out.</p>}
      <button disabled={pending} className={button("primary")}>{pending ? "Saving…" : "Save"}</button>
    </form>
  );
}

export function LockPeriodForm({ defaultPeriod }: { defaultPeriod: string }) {
  const [state, action, pending] = useActionState<SettingsState, FormData>(lockPeriod, {});
  return (
    <form action={action} className="space-y-3">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      {state.ok && <Alert tone="green">{state.ok}</Alert>}
      <div className="grid gap-3 sm:grid-cols-[10rem,1fr]">
        <div><label className={label} htmlFor="period">Month</label><input id="period" name="period" type="month" required defaultValue={defaultPeriod} className={input} /></div>
        <div><label className={label} htmlFor="note">Note (optional)</label><input id="note" name="note" maxLength={300} placeholder="e.g. Paid out to partners 15 Dec" className={input} /></div>
      </div>
      <button disabled={pending} className={button("primary")}>{pending ? "Closing…" : "Close month"}</button>
    </form>
  );
}
