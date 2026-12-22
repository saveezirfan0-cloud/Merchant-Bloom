"use client";
import { Alert, button, input, label } from "@/components/ui";
import { useFormAction, whenOk } from "@/components/useFormAction";
import { lockPeriod, setMfaPolicy, type SettingsState } from "./actions";

export function MfaPolicyForm({ policy, ownerHasMfa }: { policy: "off" | "staff" | "all"; ownerHasMfa: boolean }) {
  const { state, pending, form } = useFormAction<SettingsState>(setMfaPolicy, {});
  const opts = [
    ["off", "Optional", "Anyone can turn on two-factor for their own account."],
    ["staff", "Required for owner and staff", "ISO partner logins are not affected."],
    ["all", "Required for everyone", "Owner, staff and ISO partners. A session without a verified code reads nothing."],
  ] as const;
  return (
    <form {...form} className="space-y-3">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      {state.ok && <Alert tone="green">{state.ok}</Alert>}
      <div className="space-y-2">
        {opts.map(([value, title, hint]) => (
          <label key={value} className="flex items-start gap-3 rounded-lg border border-slate-200 p-3 text-sm text-slate-700 has-[:checked]:border-emerald-400 has-[:checked]:bg-emerald-50/50">
            <input type="radio" name="policy" value={value} defaultChecked={policy === value} className="mt-0.5" />
            <span><span className="font-medium text-slate-900">{title}</span><span className="block text-xs text-slate-500">{hint}</span></span>
          </label>
        ))}
      </div>
      <p className="text-xs text-slate-500">Enforced by the database, not just the screens.</p>
      {!ownerHasMfa && policy === "off" && <p className="text-xs text-amber-700">Set up two-factor on your own account first, so you can&apos;t lock yourself out.</p>}
      <button disabled={pending} className={button("primary")}>{pending ? "Saving…" : "Save"}</button>
    </form>
  );
}

export function LockPeriodForm({ defaultPeriod }: { defaultPeriod: string }) {
  const { state, pending, key, form } = useFormAction<SettingsState>(lockPeriod, {}, whenOk);
  return (
    <form key={key} {...form} className="space-y-3">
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
