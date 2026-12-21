import Link from "next/link";
import { getSession } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Nav, type NavItem } from "@/components/Nav";
import { Logo } from "@/components/Logo";
import { Badge } from "@/components/ui";
import { roleLabel } from "@/lib/format";
import { signOut } from "@/app/login/actions";
import { SidebarShell } from "@/components/SidebarShell";
import { OpenTutorialButton, TutorialModal } from "@/components/TutorialModal";

export const dynamic = "force-dynamic";

export default async function AppLayout({ children }: { children: React.ReactNode }) {
  const s = await getSession();
  let pendingApprovals = 0;
  if (s.isStaff) {
    const supabase = await createClient();
    const [a, b, c] = await Promise.all([
      supabase.from("correction_requests").select("id", { count: "exact", head: true }).eq("status", "pending"),
      supabase.from("merchant_change_requests").select("id", { count: "exact", head: true }).eq("status", "pending"),
      supabase.from("line_adjustments").select("id", { count: "exact", head: true }).eq("status", "pending"),
    ]);
    pendingApprovals = (a.count ?? 0) + (b.count ?? 0) + (c.count ?? 0);
  }

  const items: NavItem[] = s.isReferral
    ? [{ href: "/referrals", label: "My referrals", icon: "leads" }]
    : [
        { href: "/dashboard", label: "Dashboard", icon: "dashboard" },
        { href: "/merchants", label: "Merchants", icon: "merchants" },
        { href: "/residuals", label: "Residuals", icon: "residuals" },
        { href: "/statements", label: "Statements", icon: "statements" },
        { href: "/search", label: "Search", icon: "search" },
      ];
  if (s.isStaff) {
    items.push(
      { href: "/leads", label: "Leads", icon: "leads" },
      { href: "/tasks", label: "Tasks", icon: "tasks" },
      { href: "/approvals", label: "Approvals", icon: "approvals", badge: pendingApprovals || undefined },
      { href: "/imports", label: "Imports", icon: "imports" },
      { href: "/exceptions", label: "Exceptions", icon: "exceptions" },
      { href: "/rules", label: "Split rules", icon: "rules" },
      { href: "/money", label: "Deposits & statements", icon: "money" },
      { href: "/payouts", label: "Payouts", icon: "payouts" },
      { href: "/pricing", label: "Pricing", icon: "pricing" },
      { href: "/partners", label: "Partners", icon: "partners" },
      { href: "/processors", label: "Processors", icon: "processors" },
    );
  }
  if (s.isPrivateOwner) {
    items.push(
      { href: "/comments", label: "My comments", icon: "comments" },
      { href: "/restore", label: "Restore check", icon: "restore" },
    );
  }
  if (s.isOwner) items.push({ href: "/users", label: "Users & access", icon: "users" });
  if (s.isStaff) items.push({ href: "/audit", label: "Audit log", icon: "audit" });
  if (s.isOwner) items.push({ href: "/settings", label: "Settings", icon: "settings" });

  return (
    <div className="min-h-screen lg:pl-64 print:pl-0">
      <SidebarShell badge={pendingApprovals || undefined} brand={
        <div className="flex items-center gap-2.5 px-2">
          <Logo />
          <div>
            <div className="text-sm font-semibold text-white">Merchant Bloom</div>
            <div className="text-[11px] text-slate-500">Residual CRM</div>
          </div>
        </div>
      }>
        <Nav items={items} />
        <div className="mt-6 border-t border-white/10 pt-4 lg:mt-auto">
          <div className="px-2">
            <div className="truncate text-sm font-medium text-white">{s.profile.full_name ?? s.email}</div>
            <div className="truncate text-xs text-slate-500">{s.email}</div>
            <div className="mt-2 flex flex-wrap gap-1">
              <Badge tone={s.isIso ? "violet" : s.isOwner ? "green" : "blue"} className="!bg-white/10 !text-slate-200 !ring-white/10">
                {roleLabel[s.role]}
              </Badge>
            </div>
            {s.partner && <div className="mt-2 text-xs text-slate-400">{s.partner.name}</div>}
          </div>
          <OpenTutorialButton className="mt-3 flex w-full items-center gap-2 rounded-lg px-2 py-1.5 text-left text-xs text-emerald-300 hover:bg-white/5 hover:text-emerald-200" />
          <Link href="/account" className="block rounded-lg px-2 py-1.5 text-xs text-slate-400 hover:bg-white/5 hover:text-white">Your account &amp; two-factor</Link>
          <form action={signOut}>
            <button className="w-full rounded-lg px-2 py-1.5 text-left text-xs text-slate-400 hover:bg-white/5 hover:text-white">Sign out</button>
          </form>
        </div>
      </SidebarShell>
      <TutorialModal kind={s.isIso ? "partner" : "team"} userId={s.userId} />
      <main className="mx-auto max-w-7xl px-4 py-8 sm:px-8 print:max-w-none print:p-0">{children}</main>
    </div>
  );
}
