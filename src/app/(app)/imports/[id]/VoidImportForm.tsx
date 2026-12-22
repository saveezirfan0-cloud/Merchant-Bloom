"use client";
import { Alert, button, input, label } from "@/components/ui";
import { useFormAction } from "@/components/useFormAction";
import { voidImport, type VoidState } from "../actions";

export function VoidImportForm({ importId }: { importId: string }) {
  const { state, pending, form } = useFormAction<VoidState>(voidImport.bind(null, importId), {});
  if (state.ok) return <Alert tone="green">{state.ok}</Alert>;
  return (
    <form {...form} className="space-y-3">
      <p className="text-sm text-slate-600">
        Use this when the wrong file was imported. Its lines stay in the database for the audit trail but stop counting in
        totals, statements and exports, and the corrected file can then be imported.
      </p>
      {state.error && <Alert tone="red">{state.error}</Alert>}
      <div><label className={label} htmlFor="reason">Reason</label>
        <input id="reason" name="reason" required minLength={3} maxLength={500} placeholder="e.g. Processor sent a revised file" className={input} /></div>
      <label className="flex items-center gap-2 text-sm text-slate-700">
        <input type="checkbox" name="confirm" className="rounded border-slate-300" /> I understand this removes these lines from all totals
      </label>
      <button disabled={pending} className={button("danger")}>{pending ? "Voiding…" : "Void this import"}</button>
    </form>
  );
}
