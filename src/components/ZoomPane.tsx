"use client";
import { useRef, useState, type ReactNode } from "react";
import { button } from "@/components/ui";

/** Zoom, scroll and open or close every branch inside. */
export function ZoomPane({ children }: { children: ReactNode }) {
  const [z, setZ] = useState(100), box = useRef<HTMLDivElement>(null);
  const all = (open: boolean) => box.current?.querySelectorAll("details").forEach((d) => { d.open = open; });
  const b = button("secondary", "px-2.5 py-1 text-xs");
  return (
    <div>
      <div className="mb-3 flex flex-wrap items-center gap-2"><button type="button" className={b} onClick={() => all(true)}>Expand all</button><button type="button" className={b} onClick={() => all(false)}>Collapse all</button>
        <button type="button" aria-label="Zoom out" className={b} onClick={() => setZ((v) => Math.max(50, v - 10))}>−</button><span className="w-12 text-center text-xs tabular-nums" aria-live="polite">{z}%</span><button type="button" aria-label="Zoom in" className={b} onClick={() => setZ((v) => Math.min(150, v + 10))}>+</button></div>
      <div ref={box} className="max-h-[70vh] overflow-auto rounded-lg bg-slate-50 p-4"><div style={{ zoom: z / 100 }}>{children}</div></div>
    </div>
  );
}
