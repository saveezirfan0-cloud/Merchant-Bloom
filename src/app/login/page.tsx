import type { Metadata } from "next";
import Link from "next/link";
import { Logo } from "@/components/Logo";
import { Alert } from "@/components/ui";
import { LoginForm } from "./LoginForm";

export const metadata: Metadata = { title: "Sign in" };

const DEMO = process.env.NEXT_PUBLIC_DEMO_MODE === "true";
const demoAccounts = [
  ["Owner", "owner.demo@example.com"],
  ["Staff editor", "staff.demo@example.com"],
  ["ISO partner — Alpha (read-only)", "iso.alpha.demo@example.com"],
  ["ISO partner — Beta (read-only)", "iso.beta.demo@example.com"],
  ["Referral partner", "referral.demo@example.com"],
  ["Accountant (export only)", "cpa.demo@example.com"],
  ["Merchant (own account)", "merchant.demo@example.com"],
];

export default async function LoginPage({ searchParams }: { searchParams: Promise<{ next?: string; error?: string }> }) {
  const { next, error } = await searchParams;
  return (
    <main className="grid min-h-screen lg:grid-cols-2">
      <div className="hidden flex-col justify-between bg-slate-950 p-12 text-slate-300 lg:flex">
        <div className="flex items-center gap-3 text-white">
          <Logo className="h-9 w-9" />
          <span className="text-lg font-semibold">Merchant Bloom</span>
        </div>
        <div>
          <h1 className="text-3xl font-semibold leading-tight text-white">Merchants, ISO partners and residuals —<br />in one place you control.</h1>
          <ul className="mt-8 space-y-3 text-sm">
            <li>• Each ISO partner sees only their own merchants, enforced in the database.</li>
            <li>• Residual CSV imports that can&apos;t be double-counted.</li>
            <li>• Corrections that never overwrite the original amount — with a full audit trail.</li>
          </ul>
        </div>
        <p className="text-xs text-slate-500">All data in this demo is synthetic.</p>
      </div>
      <div className="flex items-center justify-center p-6">
        <div className="w-full max-w-sm">
          <div className="mb-8 flex items-center gap-3 lg:hidden">
            <Logo className="h-9 w-9" />
            <span className="text-lg font-semibold">Merchant Bloom</span>
          </div>
          <h2 className="text-xl font-semibold text-slate-900">Sign in</h2>
          <p className="mt-1 text-sm text-slate-500">Use the account your administrator created for you.</p>
          <div className="mt-6 space-y-4">
            {error === "no_access" && (
              <Alert tone="amber" title="No access">This account has no access: it was not given a role yet, or its access was ended. Ask an owner.</Alert>
            )}
            <LoginForm next={next} />
          </div>
          <Link href="/walkthrough" className="mt-6 flex items-center gap-2 text-sm font-medium text-emerald-700 hover:text-emerald-800">
            <span aria-hidden>▶</span> Watch the 6-minute product walkthrough
          </Link>
          {DEMO && (
            <div className="mt-8 rounded-lg border border-dashed border-slate-300 p-4 text-xs text-slate-600">
              <div className="mb-2 font-semibold text-slate-700">Demo accounts</div>
              <ul className="space-y-1">
                {demoAccounts.map(([r, e]) => (
                  <li key={e} className="flex justify-between gap-2"><span>{r}</span><code className="text-slate-500">{e}</code></li>
                ))}
              </ul>
            </div>
          )}
        </div>
      </div>
    </main>
  );
}
