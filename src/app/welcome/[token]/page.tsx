import type { Metadata } from "next";
import Link from "next/link";
import { ActionForm } from "@/components/ActionForm";
import { Field } from "@/components/fields";
import { Logo } from "@/components/Logo";
import { Alert, Card } from "@/components/ui";
import { createAdminClient } from "@/lib/supabase/admin";
import { sha256 } from "@/lib/server/crypto";
import { setPassword } from "./actions";

export const metadata: Metadata = { title: "Set your password", robots: { index: false, follow: false }, referrer: "no-referrer" };
export const dynamic = "force-dynamic";

export default async function Welcome({ params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  const { data: i } = /^[\w-]{40,50}$/.test(token) ? await createAdminClient().from("invitations").select("kind, email, expires_at, used_at, revoked_at").eq("token_hash", sha256(token)).maybeSingle() : { data: null };
  const open = i && !i.used_at && !i.revoked_at && new Date(i.expires_at) > new Date();
  return (
    <main className="mx-auto min-h-screen max-w-md px-4 py-12">
      <div className="mb-8 flex items-center gap-3"><Logo /><span className="text-lg font-semibold">Merchant Bloom</span></div>
      <Card title={i?.kind === "reset" ? "Choose a new password" : "Welcome. Choose your password"} description={open ? i.email : undefined}>
        {/* The form stays while a finished link is on screen, so its own message can be read. */}
        {open || i?.used_at ? <ActionForm action={setPassword.bind(null, token)} submit="Set password" resetOnOk={false}><Field label="New password" name="password" type="password" autoComplete="new-password" required minLength={12} hint="At least 12 characters" /><Field label="Repeat it" name="confirm" type="password" autoComplete="new-password" required minLength={12} /></ActionForm>
          : <Alert tone="amber" title="This link does not work">It may have been cancelled or run out. Ask your administrator for a new one.</Alert>}
        <p className="mt-4 text-sm"><Link href="/login" className="font-medium text-emerald-700 hover:underline">Go to sign in</Link></p>
      </Card>
    </main>
  );
}
