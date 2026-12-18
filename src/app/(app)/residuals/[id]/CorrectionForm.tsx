"use client";
import { useActionState, useEffect, useRef } from "react";
import type { CorrectionState } from "../actions";
import { Alert, button, input, label } from "@/components/ui";

export function CorrectionForm({ action, current, mode }: {
  action: (p: CorrectionState, fd: FormData) => Promise<CorrectionState>; current: number;
  /** "record" for the owner, "propose" for staff */
  mode: "record" | "propose";
}) {
  const [state, formAction, pending] = useActionState<CorrectionState, FormData>(action, {});
  const ref = useRef<HTMLFormElement>(null);
  useEffect(() => { if (state.ok) ref.current?.reset(); }, [state]);
  return (
    <form ref={ref} action={formAction} className="space-y-4">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      {state.ok && <Alert tone="green">{state.ok}</Alert>}
      <div>
        <label htmlFor="corrected_amount" className={label}>{mode === "propose" ? "Proposed amount (USD)" : "Corrected amount (USD)"}</label>
        <input id="corrected_amount" name="corrected_amount" inputMode="decimal" required placeholder={current.toFixed(2)} className={input} />
      </div>
      <div>
        <label htmlFor="reason" className={label}>Reason</label>
        <textarea id="reason" name="reason" rows={3} required minLength={3} maxLength={1000} placeholder="e.g. Processor credit memo #4471, chargeback reversal" className={input} />
      </div>
      <button type="submit" disabled={pending} className={button("primary", "w-full")}>
        {pending ? "Sending…" : mode === "propose" ? "Send for owner approval" : "Record correction"}
      </button>
      <p className="text-xs text-slate-500">
        {mode === "propose"
          ? "The owner must approve this before the residual or ISO payout changes. The original amount is never overwritten."
          : "Corrections are permanent and append-only. To undo one, record another correction."}
      </p>
    </form>
  );
}
