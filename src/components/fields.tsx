import type { InputHTMLAttributes, ReactNode } from "react";
import { EmptyState, cx, input, label as labelCls, table } from "@/components/ui";

/** Label + control. Without children it renders an <input>. */
export function Field({ label, hint, children, className, ...props }: { label: string; hint?: ReactNode; children?: ReactNode } & InputHTMLAttributes<HTMLInputElement>) {
  return (
    <label className={cx("block min-w-0", className)}>
      <span className={labelCls}>{label}</span>
      {children ?? <input {...props} className={input} />}
      {hint && <span className="mt-1 block text-xs text-slate-500">{hint}</span>}
    </label>
  );
}

export type Option = readonly [value: string, label: string] | string;
export function Select({ name, options, empty, defaultValue, required, id, ariaLabel, className }: {
  name: string; options: readonly Option[]; empty?: string; defaultValue?: string | null; required?: boolean; id?: string; ariaLabel?: string; className?: string;
}) {
  return (
    <select key={defaultValue ?? ""} name={name} id={id} defaultValue={defaultValue ?? ""} required={required} aria-label={ariaLabel} className={cx(input, className)}>
      {empty !== undefined && <option value="">{empty}</option>}
      {options.map((o) => { const [v, l] = typeof o === "string" ? [o, o[0].toUpperCase() + o.slice(1).replace(/_/g, " ")] : o; return <option key={v} value={v}>{l}</option>; })}
    </select>
  );
}

export function Check({ name, children, defaultChecked, value, required }: { name: string; children: ReactNode; defaultChecked?: boolean; value?: string; required?: boolean }) {
  return <label className="flex items-start gap-2 text-sm text-slate-700"><input type="checkbox" name={name} value={value ?? "on"} defaultChecked={defaultChecked} required={required} className="mt-0.5 rounded border-slate-300" /><span>{children}</span></label>;
}

/** Simple table. Prefix a heading with ">" to right-align that column. Give rowKeys (record ids) when rows hold forms, so typed text stays with its record. */
export function DataTable({ head, rows, rowKeys, empty = "Nothing here yet", foot }: { head: string[]; rows: ReactNode[][]; rowKeys?: readonly (string | number)[]; empty?: string; foot?: ReactNode[] }) {
  if (!rows.length) return <EmptyState title={empty} />;
  const right = head.map((h) => h.startsWith(">"));
  return (
    <div className={table.wrap}>
      <table className={table.table + " w-full"}>
        <thead><tr>{head.map((h, i) => <th key={i} className={right[i] ? table.thRight : table.th}>{h.replace(/^>/, "") || <span className="sr-only">Actions</span>}</th>)}</tr></thead>
        <tbody>{rows.map((r, i) => <tr key={rowKeys?.[i] ?? i} className={table.row}>{r.map((c, j) => <td key={j} className={right[j] ? table.tdRight : table.td + " !whitespace-normal align-top"}>{c}</td>)}</tr>)}</tbody>
        {foot && <tfoot><tr className="font-semibold">{foot.map((c, j) => <td key={j} className={right[j] ? table.tdRight : table.td}>{c}</td>)}</tr></tfoot>}
      </table>
    </div>
  );
}
export const Muted = ({ children }: { children: ReactNode }) => <div className="text-xs text-slate-500">{children}</div>;
