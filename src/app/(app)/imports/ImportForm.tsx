"use client";
import Link from "next/link";
import { importResiduals, type ImportState } from "./actions";
import { Alert, button, input, label } from "@/components/ui";
import { useFormAction } from "@/components/useFormAction";
import { money } from "@/lib/format";

export function ImportForm({ processors, programs, defaultPeriod }: { processors: string[]; programs: { id: string; label: string }[]; defaultPeriod: string }) {
  const { state, pending, key, form } = useFormAction<ImportState>(importResiduals, {}, (s) => s.result?.status === "ok");
  const r = state.result;
  return (
    <div className="space-y-5">
      <form key={key} {...form} className="grid gap-4 sm:grid-cols-2">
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
          <label htmlFor="program_id" className={label}>Program (when the file covers one program only)</label>
          <select id="program_id" name="program_id" className={input}><option value="">Whole processor</option>{programs.map((p) => <option key={p.id} value={p.id}>{p.label}</option>)}</select>
          <p className="mt-1 text-xs text-slate-500">Each program can have its own file layout.</p>
        </div>
        <label className="flex items-center gap-2 text-sm text-slate-600 sm:col-span-2">
          <input type="checkbox" name="partial" /> Partial file (don&apos;t flag active accounts missing from it)
        </label>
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
      {r?.status === "layout_changed" && (
        <Alert tone="amber" title="File layout changed — nothing was imported">
          <p>The columns differ from mapping version {r.layout_version}. The owner reviews the new layout in the exception queue before this file can post.</p>
          <p className="mt-1 text-xs">Expected: {r.expected_headers?.join(", ")}<br />Found: {r.found_headers?.join(", ")}</p>
          <Link href="/exceptions" className="mt-2 inline-block font-medium underline">Open the exception queue →</Link>
        </Alert>
      )}
      {r?.status === "ok" && (
        <Alert tone={r.duplicates || r.errors || r.held || r.revisions || r.ambiguous || r.missing_rows ? "amber" : "green"} title={`Imported ${state.fileName}`}>
          <ul className="mt-1 grid gap-x-6 gap-y-1 sm:grid-cols-2">
            <li>File control total <b>{money(r.control_total ?? 0)}</b> · {r.total_rows} row(s)</li>
            <li><b>{r.inserted}</b> new line(s) recorded ({money(r.inserted_amount ?? 0)})</li>
            <li><b>{r.duplicates}</b> already imported — skipped</li>
            <li><b>{r.errors}</b> row(s) rejected</li>
            <li><b>{r.held}</b> held for review ({money(r.held_amount ?? 0)} unresolved)</li>
            <li><b>{r.revisions}</b> revised amount(s) staged for owner approval</li>
            <li><b>{r.ambiguous}</b> changed row(s) without a line ID held for a decision</li>
            <li><b>{(r.missing_rows ?? 0) + (r.missing_expected ?? 0)}</b> missing row(s) / expected account(s) flagged</li>
          </ul>
          {(r.held || r.ambiguous || r.missing_rows || r.missing_expected) ? <Link href="/exceptions" className="mt-2 mr-4 inline-block font-medium underline">Review exceptions →</Link> : null}
          <Link href={`/imports/${r.import_id}`} className="mt-2 inline-block font-medium underline">Review import details →</Link>
        </Alert>
      )}
      </div>
    </div>
  );
}
