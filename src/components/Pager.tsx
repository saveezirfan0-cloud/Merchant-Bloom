import Link from "next/link";
import { button } from "@/components/ui";

/** Previous / next links that keep every other filter in the address. */
export function Pager({ path, query, page, size, total }: { path: string; query: Record<string, string | undefined>; page: number; size: number; total: number }) {
  if (total <= size) return <p className="px-5 py-3 text-xs text-slate-500">{total} record{total === 1 ? "" : "s"}</p>;
  const to = (p: number) => { const q = new URLSearchParams(Object.entries({ ...query, page: p > 1 ? String(p) : undefined }).filter((e): e is [string, string] => Boolean(e[1]))); return `${path}?${q}`; };
  const last = Math.ceil(total / size);
  return (
    <nav aria-label="Pages" className="flex items-center justify-between gap-3 px-5 py-3 text-xs text-slate-500">
      <span>{(page - 1) * size + 1} to {Math.min(page * size, total)} of {total}</span>
      <span className="flex gap-2">{page > 1 && <Link className={button("secondary", "px-2 py-1 text-xs")} href={to(page - 1)}>Previous</Link>}{page < last && <Link className={button("secondary", "px-2 py-1 text-xs")} href={to(page + 1)}>Next</Link>}</span>
    </nav>
  );
}
export const pageOf = (v?: string) => Math.max(1, Math.floor(Number(v)) || 1);
