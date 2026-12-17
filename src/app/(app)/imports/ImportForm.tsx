"use client";
import Link from "next/link";
import { useActionState } from "react";
import { importResiduals, type ImportState } from "./actions";
import { Alert, button, input, label } from "@/components/ui";
import { money } from "@/lib/format";

export function ImportForm({ processors, defaultPeriod }: { processors: string[]; defaultPeriod: string }) {
  const [state, action, pending] = useActionState<ImportState, FormData>(importResiduals, {});
  const r = state.result;
  return (
    <div className="space-y-5">
      <form action={action} className="grid gap-4 sm:grid-cols-2">
        <div className="sm:col-span-2">
          <label htmlFor="file" className={label}>Processor residual file (.csv)</label>
          <input id="file" name="file" type="file" accept=".csv,text/csv" required
            className="block w-full text-sm text-slate-600 file:mr-4 file:rounded-lg file:border-0 file:bg-emerald-50 file:px-4 file:py-2 file:text-sm file:font-medium file:text-emerald-700 hover:file:bg-emerald-100" />
        </div>
        <div>
          <label htmlFor="processor" className={label}>Processor</label>
          <input id="processor" name="processor" list="processors" required placeholder="e.g. Northline Processing" className={input} />
          <datalist id="processors">{processors.map((p) => <option key={p} value={p} />)}</datalist>
        </div>
        <div>
          <label htmlFor="period" className={label}>Residual month</label>
          <input id="period" name="period" type="month" required defaultValue={defaultPeriod} className={input} />
        </div>
        <div className="sm:col-span-2">
          <button type="submit" disabled={pending} className={button("primary")}>{pending ? "Importing…" : "Import file"}</button>
        </div>
      </form>

      <div data-import-result={pending ? "pending" : state.error || r ? "done" : "idle"} className="space-y-3">
      {state.error && <Alert tone="red" title="Import failed">{state.error}</Alert>}
      {r?.status === "duplicate_file" && (
        <Alert tone="amber" title="Duplicate file — nothing was imported">
          <p>This exact file was already imported{r.imported_at ? ` on ${new Date(r.imported_at).toLocaleString("en-US", { timeZone: "America/New_York" })} ET` : ""} as <b>{r.file_name}</b>. No residuals were added or changed.</p>
          <Link href={`/imports/${r.import_id}`} className="mt-2 inline-block font-medium underline">View the original import →</Link>
        </Alert>
      )}
      {r?.status === "ok" && (
        <Alert tone={r.duplicates || r.errors ? "amber" : "green"} title={`Imported ${state.fileName}`}>
          <ul className="mt-1 grid gap-x-6 gap-y-1 sm:grid-cols-2">
            <li><b>{r.inserted}</b> of {r.total_rows} row(s) added ({money(r.inserted_amount ?? 0)})</li>
            <li><b>{r.duplicates}</b> duplicate row(s) skipped</li>
            <li><b>{r.errors}</b> row(s) rejected</li>
            <li><b>{r.new_merchants}</b> new merchant(s) created as unassigned</li>
          </ul>
          <Link href={`/imports/${r.import_id}`} className="mt-2 inline-block font-medium underline">Review import details →</Link>
        </Alert>
      )}
      </div>
    </div>
  );
}
