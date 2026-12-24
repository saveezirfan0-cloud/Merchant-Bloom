import Link from "next/link";
import { getSession } from "@/lib/auth";
import { mayOpen } from "@/lib/page-modules";
import { createClient } from "@/lib/supabase/server";
import { Nav, type NavGroup, type NavItem } from "@/components/Nav";
import { Logo } from "@/components/Logo";
import { Badge } from "@/components/ui";
import { roleLabel } from "@/lib/format";
import { signOut } from "@/app/login/actions";
import { SidebarShell } from "@/components/SidebarShell";
import { AlertWatch } from "@/components/DesktopAlerts";
import { OpenTutorialButton, TutorialModal } from "@/components/TutorialModal";

export const dynamic = "force-dynamic";

export default async function AppLayout({ children }: { children: React.ReactNode }) {
  const s = await getSession();
  let pendingApprovals = 0, alerts = 0;
  if (s.isStaff) {
    const supabase = await createClient();
    const [a, b, c, d] = await Promise.all([
      supabase.from("correction_requests").select("id", { count: "exact", head: true }).eq("status", "pending"),
      supabase.from("merchant_change_requests").select("id", { count: "exact", head: true }).eq("status", "pending"),
      supabase.from("line_adjustments").select("id", { count: "exact", head: true }).eq("status", "pending"),
      supabase.from("alerts").select("id", { count: "exact", head: true }).is("read_at", null).is("resolved_at", null),
    ]);
    pendingApprovals = (a.count ?? 0) + (b.count ?? 0) + (c.count ?? 0);
    alerts = d.count ?? 0;
  }

  const only = (href: string, label: string, icon: NavItem["icon"]): NavGroup[] => [{ items: [{ href, label, icon }] }];
  const book: NavItem[] = [
    { href: "/dashboard", label: "Dashboard", icon: "dashboard" },
    { href: "/merchants", label: "Merchants", icon: "merchants" },
    { href: "/residuals", label: "Residuals", icon: "residuals" },
    { href: "/statements", label: "Statements", icon: "statements" },
    { href: "/search", label: "Search", icon: "search" },
  ];
  const owner = (...i: NavItem[]) => (s.isOwner ? i : []);
  const groups: NavGroup[] =
    s.role === "referral" ? [{ items: [{ href: "/referrals", label: "My referrals", icon: "leads" }, { href: "/submit-lead", label: "Submit a lead", icon: "partners" }] }]
    : s.role === "cpa" ? only("/cpa", "Accounting export", "statements")
    : s.role === "merchant" ? only("/portal", "My account", "merchants")
    : s.isIso ? [{ items: [...book, { href: "/submit-lead", label: "Submit a lead", icon: "leads" }] }]
    : [
        { items: [{ href: "/my-day", label: "My day", icon: "day" }, { href: "/inbox", label: "Alerts", icon: "exceptions", badge: alerts || undefined }, ...book] },
        { title: "Directory", items: [
          { href: "/companies", label: "Companies", icon: "merchants" },
          { href: "/contacts", label: "Contacts", icon: "users" },
          { href: "/partners", label: "Partners", icon: "partners" },
          { href: "/partners/tree", label: "Agent tree", icon: "link" },
        ] },
        { title: "Work", items: [
          { href: "/cases", label: "Cases", icon: "cases" },
          { href: "/tasks", label: "Tasks", icon: "tasks" },
          { href: "/meetings", label: "Meetings", icon: "calendar" },
          { href: "/leads", label: "Leads", icon: "leads" },
          { href: "/applications", label: "Applications", icon: "approvals" },
          { href: "/opportunities", label: "Follow-ups", icon: "chart" },
          { href: "/approvals", label: "Approvals", icon: "approvals", badge: pendingApprovals || undefined },
          { href: "/questions", label: "Partner questions", icon: "comments" },
        ] },
        { title: "Money", items: [
          { href: "/imports", label: "Imports", icon: "imports" },
          { href: "/exceptions", label: "Exceptions", icon: "exceptions" },
          { href: "/rules", label: "Split rules", icon: "rules" },
          { href: "/items", label: "Per-item payments", icon: "tasks" },
          { href: "/money", label: "Deposits & statements", icon: "money" },
          { href: "/payouts", label: "Payouts", icon: "payouts" },
          { href: "/bank-register", label: "Bank register", icon: "money" },
          ...(s.isStaff && !s.isOwner ? [{ href: "/my-commissions", label: "My commissions", icon: "payouts" } as NavItem] : []),
          ...owner({ href: "/performance", label: "Performance", icon: "chart" }, { href: "/daily", label: "Daily figures", icon: "chart" }, { href: "/profit", label: "Owner profit", icon: "chart" }, { href: "/cpa", label: "Accounting export", icon: "statements" }),
        ] },
        { title: "Agreements", items: [
          { href: "/signing", label: "Signing", icon: "sign" },
          { href: "/signing/docusign", label: "DocuSign", icon: "sign" },
          { href: "/vault", label: "Document vault", icon: "vault" },
          { href: "/agreements", label: "Renewals", icon: "calendar" },
          { href: "/pricing", label: "Pricing", icon: "pricing" },
          { href: "/rates", label: "Rates & calculators", icon: "scale" },
          ...owner({ href: "/compare", label: "Compare schedules", icon: "scale" }, { href: "/schedule-audit", label: "Schedule audit", icon: "audit" }, { href: "/replay", label: "Replay terms", icon: "restore" }, { href: "/portfolios", label: "Portfolio purchase", icon: "merchants" }),
        ] },
        { title: "Operations", items: [
          { href: "/processors", label: "Processors", icon: "processors" },
          { href: "/connections", label: "Connections", icon: "link" },
          { href: "/workbook", label: "Processor workbook", icon: "statements" },
          { href: "/equipment", label: "Equipment", icon: "processors" },
          { href: "/mailbox", label: "Support mailbox", icon: "mail" },
          { href: "/activity", label: "Account activity", icon: "chart" },
          ...owner({ href: "/locations", label: "Cost by location", icon: "chart" }),
          { href: "/continuity", label: "Continuity", icon: "restore" },
          { href: "/migration", label: "Migration", icon: "imports" },
        ] },
        { title: s.isOwner ? "Owner" : undefined, items: [
          ...(s.isPrivateOwner ? [{ href: "/comments", label: "My comments", icon: "comments" }, { href: "/restore", label: "Restore check", icon: "restore" }] as NavItem[] : []),
          ...owner({ href: "/overview", label: "Access & backups", icon: "vault" }, { href: "/users", label: "Users & access", icon: "users" }),
          { href: "/exports", label: "Exports", icon: "imports" },
          { href: "/audit", label: "Audit log", icon: "audit" },
          ...owner({ href: "/settings", label: "Settings", icon: "settings" }),
        ] },
      ];
  const brand = s.isIso ? s.partner?.brand_name : null;

  // The tours show the office and the ISO portal. The one-screen logins have none.
  const tour = s.isStaff ? "team" : s.isIso ? "partner" : null;
  return (
    <div className="min-h-screen lg:pl-64 print:pl-0" style={s.isIso && s.partner?.brand_color ? { borderTop: `4px solid ${s.partner.brand_color}` } : undefined}>
      <a href="#main" className="sr-only focus:not-sr-only focus:fixed focus:left-3 focus:top-3 focus:z-50 focus:rounded-lg focus:bg-white focus:px-4 focus:py-2 focus:text-sm focus:font-medium focus:text-slate-900 focus:shadow-lg">Skip to the content</a>
      <SidebarShell badge={pendingApprovals + alerts || undefined} brand={
        <div className="flex items-center gap-2.5 px-2">
          <Logo />
          <div>
            <div className="text-sm font-semibold text-white">{brand ?? "Merchant Bloom"}</div>
            <div className="text-[11px] text-slate-400">{brand ? "Powered by Merchant Bloom" : "Residual CRM"}</div>
          </div>
        </div>
      }>
        <Nav groups={groups.map((g) => ({ ...g, items: g.items.filter((i) => mayOpen(i.href, s.modules)) }))} />
        <div className="mt-6 border-t border-white/10 pt-4 lg:mt-auto">
          <div className="px-2">
            <div className="truncate text-sm font-medium text-white">{s.profile.full_name ?? s.email}</div>
            <div className="truncate text-xs text-slate-400">{s.email}</div>
            <div className="mt-2 flex flex-wrap gap-1">
              <Badge tone={s.isIso ? "violet" : s.isOwner ? "green" : "blue"} className="!bg-white/10 !text-slate-200 !ring-white/10">
                {roleLabel[s.role]}
              </Badge>
            </div>
            {s.partner && <div className="mt-2 text-xs text-slate-400">{s.partner.name}</div>}
          </div>
          {tour && <OpenTutorialButton className="mt-3 flex w-full items-center gap-2 rounded-lg px-2 py-1.5 text-left text-xs text-emerald-300 hover:bg-white/5 hover:text-emerald-200" />}
          <Link href="/account" className="block rounded-lg px-2 py-1.5 text-xs text-slate-400 hover:bg-white/5 hover:text-white">Your account &amp; two-factor</Link>
          <form action={signOut}>
            <button className="w-full rounded-lg px-2 py-1.5 text-left text-xs text-slate-400 hover:bg-white/5 hover:text-white">Sign out</button>
          </form>
        </div>
      </SidebarShell>
      {s.isStaff && <AlertWatch />}
      {tour && <TutorialModal kind={tour} userId={s.userId} />}
      <main id="main" tabIndex={-1} className="outline-none mx-auto max-w-7xl px-4 py-8 sm:px-8 print:max-w-none print:p-0">{children}</main>
    </div>
  );
}
