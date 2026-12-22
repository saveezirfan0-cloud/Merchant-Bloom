"use client";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { cx } from "@/components/ui";

export type NavItem = { href: string; label: string; icon: keyof typeof icons; badge?: number };
export type NavGroup = { title?: string; items: NavItem[] };

const icons = {
  dashboard: "M3 13h8V3H3v10zm0 8h8v-6H3v6zm10 0h8V11h-8v10zm0-18v6h8V3h-8z",
  merchants: "M4 4h16v2H4zm0 4h16l-1 12H5L4 8zm5 3v6h2v-6H9zm4 0v6h2v-6h-2z",
  residuals: "M3 17l6-6 4 4 8-8M15 7h6v6",
  statements: "M7 3h7l5 5v13H7zM14 3v5h5M10 13h6M10 17h6",
  approvals: "M9 12l2 2 4-4M12 3l7 4v5c0 4.5-3 8-7 9-4-1-7-4.5-7-9V7l7-4z",
  imports: "M12 3v12m0 0l-4-4m4 4l4-4M4 17v3h16v-3",
  partners: "M16 11a4 4 0 10-8 0 4 4 0 008 0zM4 21a8 8 0 0116 0",
  users: "M12 12a4 4 0 100-8 4 4 0 000 8zm-7 9a7 7 0 0114 0M19 8v6m3-3h-6",
  audit: "M9 5h10M9 12h10M9 19h10M5 5h.01M5 12h.01M5 19h.01",
  leads: "M3 5h18l-7 8v6l-4 2v-8L3 5z",
  tasks: "M9 11l3 3 8-8M20 12v7a2 2 0 01-2 2H6a2 2 0 01-2-2V5a2 2 0 012-2h9",
  search: "M11 19a8 8 0 100-16 8 8 0 000 16zm10 2l-4.3-4.3",
  exceptions: "M12 9v4m0 4h.01M10.3 3.9L1.8 18a2 2 0 001.7 3h17a2 2 0 001.7-3L13.7 3.9a2 2 0 00-3.4 0z",
  processors: "M4 6h16M4 12h16M4 18h16M8 3v6M16 9v6M10 15v6",
  rules: "M12 3v18M3 12h18M5 5l14 14",
  money: "M12 3v18M17 7H9.5a3.5 3.5 0 000 7h5a3.5 3.5 0 010 7H6",
  payouts: "M3 7h18v10H3zM7 12h.01M17 12h.01M12 14a2 2 0 100-4 2 2 0 000 4z",
  pricing: "M20 12l-8 8-9-9V3h8l9 9zM7.5 7.5h.01",
  comments: "M21 12a8 8 0 01-11.5 7.2L3 21l1.8-6.5A8 8 0 1121 12z",
  restore: "M3 12a9 9 0 109-9 9 9 0 00-6.4 2.6L3 8M3 3v5h5",
  day: "M12 8v4l3 2M12 21a9 9 0 100-18 9 9 0 000 18z",
  cases: "M4 5h16v11H8l-4 4V5zM8 9h8M8 12h5",
  mail: "M3 6h18v12H3zM3 7l9 7 9-7",
  link: "M10 14a4 4 0 005.7 0l3-3a4 4 0 00-5.7-5.7l-1 1M14 10a4 4 0 00-5.7 0l-3 3a4 4 0 005.7 5.7l1-1",
  sign: "M4 20h16M6 16l1-4 9-9 3 3-9 9-4 1z",
  vault: "M4 4h16v16H4zM12 16a4 4 0 100-8 4 4 0 000 8zM12 12h.01M20 8h1M20 16h1",
  calendar: "M4 6h16v15H4zM4 10h16M8 3v4M16 3v4",
  chart: "M4 20V4M4 20h16M8 16v-5M12 16V8M16 16v-3",
  scale: "M12 3v18M7 21h10M5 7h14M5 7l-3 7h6L5 7zM19 7l-3 7h6l-3-7z",
  settings: "M12 15a3 3 0 100-6 3 3 0 000 6zM19.4 15a1.7 1.7 0 00.3 1.8l.1.1a2 2 0 11-2.8 2.8l-.1-.1a1.7 1.7 0 00-1.8-.3 1.7 1.7 0 00-1 1.5V21a2 2 0 11-4 0v-.1a1.7 1.7 0 00-1.1-1.5 1.7 1.7 0 00-1.8.3l-.1.1a2 2 0 11-2.8-2.8l.1-.1a1.7 1.7 0 00.3-1.8 1.7 1.7 0 00-1.5-1H3a2 2 0 110-4h.1a1.7 1.7 0 001.5-1.1 1.7 1.7 0 00-.3-1.8l-.1-.1a2 2 0 112.8-2.8l.1.1a1.7 1.7 0 001.8.3H9a1.7 1.7 0 001-1.5V3a2 2 0 114 0v.1a1.7 1.7 0 001 1.5 1.7 1.7 0 001.8-.3l.1-.1a2 2 0 112.8 2.8l-.1.1a1.7 1.7 0 00-.3 1.8V9a1.7 1.7 0 001.5 1H21a2 2 0 110 4h-.1a1.7 1.7 0 00-1.5 1z",
};

export function Nav({ groups }: { groups: NavGroup[] }) {
  const path = usePathname();
  // The longest matching address wins, so /partners/tree does not also light up /partners.
  const best = groups.flatMap((g) => g.items).filter((it) => path === it.href || path.startsWith(`${it.href}/`)).sort((a, b) => b.href.length - a.href.length)[0]?.href;
  return (
    <nav className="space-y-5">
      {groups.filter((g) => g.items.length).map((g, i) => (
        <div key={g.title ?? i} className="space-y-0.5">
          {g.title && <div className="px-3 pb-1 text-[10px] font-semibold uppercase tracking-wider text-slate-500">{g.title}</div>}
          {g.items.map((it) => {
            const active = it.href === best;
            return (
              <Link key={it.href} href={it.href} aria-current={active ? "page" : undefined}
                className={cx("flex items-center gap-3 rounded-lg px-3 py-1.5 text-sm font-medium transition",
                  active ? "bg-white/10 text-white" : "text-slate-400 hover:bg-white/5 hover:text-white")}>
                <svg viewBox="0 0 24 24" className="h-4 w-4 shrink-0" fill="none" stroke="currentColor" strokeWidth={1.8} strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
                  <path d={icons[it.icon]} />
                </svg>
                {it.label}
                {it.badge ? <span className="ml-auto rounded-full bg-amber-400 px-1.5 py-0.5 text-[10px] font-semibold leading-none text-slate-950" aria-label={`${it.badge} waiting`}>{it.badge}</span> : null}
              </Link>
            );
          })}
        </div>
      ))}
    </nav>
  );
}
