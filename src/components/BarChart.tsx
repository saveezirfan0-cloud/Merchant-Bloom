import { moneyShort, periodLabel } from "@/lib/format";

export type Bar = { period: string; value: number; secondary?: number };

/** Lightweight SVG-free bar chart (pure CSS), no client JS needed. */
export function BarChart({ data, primaryLabel, secondaryLabel }: { data: Bar[]; primaryLabel: string; secondaryLabel?: string }) {
  const max = Math.max(1, ...data.map((d) => d.value));
  return (
    <div>
      <div className="flex h-48 items-end gap-1 sm:gap-3">
        {data.map((d) => (
          <div key={d.period} className="group flex h-full min-w-0 flex-1 flex-col justify-end">
            <div className="mb-1 hidden text-center text-[11px] font-medium tabular-nums text-slate-500 opacity-0 transition group-hover:opacity-100 sm:block">
              {moneyShort(d.value)}
            </div>
            <div className="relative w-full overflow-hidden rounded-t-md bg-emerald-500/90" style={{ height: `${(d.value / max) * 100}%` }}
              title={`${periodLabel(d.period)}: ${moneyShort(d.value)}`}>
              {d.secondary !== undefined && d.value > 0 && (
                <div className="absolute inset-x-0 bottom-0 bg-emerald-800/80" style={{ height: `${(d.secondary / d.value) * 100}%` }} />
              )}
            </div>
          </div>
        ))}
      </div>
      <div className="mt-2 flex gap-1 border-t border-slate-200 pt-2 sm:gap-3">
        {data.map((d) => (
          <div key={d.period} className="min-w-0 flex-1 text-center text-[10px] text-slate-500 sm:text-[11px]">{periodLabel(d.period)}</div>
        ))}
      </div>
      <div className="mt-3 flex gap-4 text-xs text-slate-500">
        <span className="flex items-center gap-1.5"><span className="h-2.5 w-2.5 rounded-sm bg-emerald-500" />{primaryLabel}</span>
        {secondaryLabel && <span className="flex items-center gap-1.5"><span className="h-2.5 w-2.5 rounded-sm bg-emerald-800" />{secondaryLabel}</span>}
      </div>
    </div>
  );
}
