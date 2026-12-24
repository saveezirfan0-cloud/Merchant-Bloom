"use client";
import { useState } from "react";
import { button, cx, input } from "@/components/ui";

export type Column = { key: string; label: string; type?: "text" | "number" | "check" | "select" | "date"; options?: readonly (readonly [string, string])[]; wide?: boolean; placeholder?: string };
type Row = Record<string, string | boolean>;

/** Add, remove and reorder rows of a fixed shape. The rows travel in one hidden field as JSON; the database checks them. */
export function RowsEditor({ name, columns, initial = [], add = "Add a row", blank = {} }: { name: string; columns: Column[]; initial?: Row[]; add?: string; blank?: Row }) {
  const fresh = (): Row => ({ ...Object.fromEntries(columns.map((c) => [c.key, c.type === "check" ? false : c.type === "select" ? c.options?.[0]?.[0] ?? "" : ""])), ...blank });
  const [rows, setRows] = useState<{ id: number; r: Row }[]>(() => (initial.length ? initial : [fresh()]).map((r, i) => ({ id: i, r: { ...fresh(), ...r } })));
  const [next, setNext] = useState(1000);
  const set = (id: number, k: string, v: string | boolean) => setRows((x) => x.map((y) => (y.id === id ? { ...y, r: { ...y.r, [k]: v } } : y)));
  const move = (i: number, d: number) => setRows((x) => { const y = [...x]; [y[i], y[i + d]] = [y[i + d], y[i]]; return y; });
  const small = input + " h-9 py-1 text-sm";
  return (
    <div>
      <input type="hidden" name={name} value={JSON.stringify(rows.map((x) => x.r))} />
      <div className="relative overflow-x-auto"><table className="min-w-full text-sm"><thead><tr>{columns.map((c) => <th key={c.key} className="px-1 pb-1 text-left text-xs font-medium text-slate-500">{c.label}</th>)}<th><span className="sr-only">Actions</span></th></tr></thead>
        <tbody>{rows.map((x, i) => <tr key={x.id}>{columns.map((c) => { const id = `${name}-${x.id}-${c.key}`, label = `${c.label}, row ${i + 1}`; return (
          <td key={c.key} className={cx("px-1 py-1", c.wide ? "min-w-56" : c.type === "check" ? "text-center" : "min-w-28")}>
            {c.type === "check" ? <input id={id} aria-label={label} type="checkbox" checked={Boolean(x.r[c.key])} onChange={(e) => set(x.id, c.key, e.target.checked)} className="rounded border-slate-300" />
              : c.type === "select" ? <select id={id} aria-label={label} value={String(x.r[c.key] ?? "")} onChange={(e) => set(x.id, c.key, e.target.value)} className={small}>{c.options?.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select>
              : <input id={id} aria-label={label} type={c.type === "date" ? "date" : "text"} inputMode={c.type === "number" ? "decimal" : undefined} placeholder={c.placeholder} value={String(x.r[c.key] ?? "")} onChange={(e) => set(x.id, c.key, e.target.value)} className={small} />}
          </td>); })}
          <td className="whitespace-nowrap px-1"><button type="button" aria-label={`Move row ${i + 1} up`} disabled={!i} onClick={() => move(i, -1)} className={button("ghost", "px-1.5 py-1 text-xs")}>↑</button><button type="button" aria-label={`Move row ${i + 1} down`} disabled={i === rows.length - 1} onClick={() => move(i, 1)} className={button("ghost", "px-1.5 py-1 text-xs")}>↓</button><button type="button" aria-label={`Remove row ${i + 1}`} onClick={() => setRows((r) => r.filter((y) => y.id !== x.id))} className={button("ghost", "px-1.5 py-1 text-xs text-rose-700")}>Remove</button></td></tr>)}</tbody></table></div>
      <button type="button" className={button("secondary", "mt-2 px-2.5 py-1 text-xs")} onClick={() => { setRows((r) => [...r, { id: next, r: fresh() }]); setNext(next + 1); }}>{add}</button>
    </div>
  );
}
