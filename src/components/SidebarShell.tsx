"use client";
import { useEffect, useState } from "react";
import { usePathname } from "next/navigation";

/**
 * Sidebar that is always open on desktop and collapses to a top bar with a
 * Menu button on phones (closes again after navigating).
 */
export function SidebarShell({ brand, badge, children }: { brand: React.ReactNode; badge?: number; children: React.ReactNode }) {
  const [open, setOpen] = useState(false);
  const pathname = usePathname();
  useEffect(() => { setOpen(false); }, [pathname]);
  return (
    <aside className="print:hidden flex flex-col bg-slate-950 px-4 py-3 lg:fixed lg:inset-y-0 lg:left-0 lg:w-64 lg:overflow-y-auto lg:py-5">
      <div className="flex items-center justify-between gap-2 lg:mb-6">
        {brand}
        <button type="button" onClick={() => setOpen((o) => !o)} aria-expanded={open} aria-controls="sidebar-menu"
          className="relative rounded-lg px-3 py-1.5 text-sm font-medium text-slate-200 ring-1 ring-white/15 hover:bg-white/5 lg:hidden">
          {open ? "Close" : "Menu"}
          {!open && !!badge && <span className="absolute -right-1.5 -top-1.5 grid h-4 min-w-4 place-items-center rounded-full bg-amber-400 px-1 text-[10px] font-semibold text-slate-950">{badge}</span>}
        </button>
      </div>
      <div id="sidebar-menu" onClick={(e) => { if ((e.target as Element).closest("a")) setOpen(false); }} className={`${open ? "flex" : "hidden"} mt-4 flex-1 flex-col lg:mt-0 lg:flex`}>{children}</div>
    </aside>
  );
}
