import type { Metadata } from "next";
import Link from "next/link";
import { loadSession } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Alert, Badge, Card, PageHeader, button } from "@/components/ui";
import { Logo } from "@/components/Logo";
import { roleLabel } from "@/lib/format";
import { signOut } from "@/app/login/actions";
import { EnrollMfa, PasswordForm, VerifyMfa } from "./AccountForms";
import { removeFactor } from "./actions";

export const metadata: Metadata = { title: "Your account" };
export const dynamic = "force-dynamic";

export default async function AccountPage({ searchParams }: { searchParams: Promise<{ required?: string; error?: string }> }) {
  const { required, error } = await searchParams;
  const s = await loadSession();
  const supabase = await createClient();
  const { data: factors } = await supabase.auth.mfa.listFactors();
  const verified = (factors?.totp ?? []).filter((f) => f.status === "verified");
  const blocked = s.needsPasswordChange || s.needsMfa;

  return (
    <div className="min-h-screen bg-slate-50">
      <header className="flex items-center justify-between border-b border-slate-200 bg-white px-6 py-3">
        <div className="flex items-center gap-2.5"><Logo className="h-7 w-7" /><span className="text-sm font-semibold">Merchant Bloom</span></div>
        <div className="flex items-center gap-3">
          {!blocked && <Link href="/dashboard" className={button("secondary")}>Back to app</Link>}
          <form action={signOut}><button className={button("ghost")}>Sign out</button></form>
        </div>
      </header>
      <main className="mx-auto max-w-2xl space-y-6 px-4 py-8">
        <PageHeader title="Your account"
          description={<span className="flex items-center gap-2">{s.email} <Badge tone="blue">{roleLabel[s.role]}</Badge></span>} />

        {required === "password" && s.needsPasswordChange && (
          <Alert tone="amber" title="Choose your own password">You signed in with a temporary password. Set a new one to continue.</Alert>
        )}
        {required === "mfa" && s.needsMfa && (
          <Alert tone="amber" title="Two-factor authentication required">
            {verified.length ? "Enter the code from your authenticator app to continue." : "Your organisation requires two-factor authentication for your account. Set it up to continue."}
          </Alert>
        )}
        {error === "mfa_required" && <Alert tone="red">Two-factor is required for your role and can&apos;t be removed.</Alert>}

        <Card title="Password">
          <PasswordForm />
        </Card>

        {!s.needsPasswordChange && (
          <Card title="Two-factor authentication"
            description={s.allMfaRequired || (s.isStaff && s.staffMfaRequired)
              ? "Required for your account by your organisation."
              : s.isStaff ? "Recommended for owner and staff accounts." : "Optional extra protection for your account."}>
            {verified.length === 0 && <EnrollMfa />}
            {verified.length > 0 && s.aal !== "aal2" && <VerifyMfa />}
            {verified.length > 0 && s.aal === "aal2" && (
              <div className="space-y-3 text-sm">
                <p className="flex items-center gap-2"><Badge tone="green">On</Badge> Your authenticator app is set up and verified for this session.</p>
                {!(s.allMfaRequired || (s.isStaff && s.staffMfaRequired)) && (
                  <form action={removeFactor.bind(null, verified[0].id)}>
                    <button className={button("secondary")}>Turn off two-factor</button>
                  </form>
                )}
              </div>
            )}
          </Card>
        )}
      </main>
    </div>
  );
}
