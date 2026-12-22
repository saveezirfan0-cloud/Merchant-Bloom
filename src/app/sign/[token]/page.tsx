import type { Metadata } from "next";
import { cookies, headers } from "next/headers";
import { createAdminClient } from "@/lib/supabase/admin";
import { Alert, Card } from "@/components/ui";
import { Logo } from "@/components/Logo";
import { sha256 } from "@/lib/server/crypto";
import { clientIp } from "@/lib/server/site";
import { demoInbox } from "@/lib/server/mailer";
import { complete, decline, sendCode, verifyCode } from "./actions";
import { CodeStep, SignForm } from "./SignFlow";

export const metadata: Metadata = { title: "Sign agreement", robots: { index: false, follow: false }, referrer: "no-referrer" };
export const dynamic = "force-dynamic";

const CLOSED: Record<string, [string, string]> = {
  signed: ["Signed", "Your agreement is signed and is being filed."], completed: ["Signed", "This agreement is complete. Nothing more is needed."],
  review: ["Being checked", "Merchant Bloom is confirming your details."], declined: ["Declined", "This agreement was declined."], expired: ["Link expired", "Ask Merchant Bloom for a new link."],
};

export default async function SignPage({ params }: { params: Promise<{ token: string }> }) {
  const { token } = await params; const h = await headers();
  const admin = createAdminClient(), hash = sha256(token);
  const { data: e } = /^[\w-]{40,50}$/.test(token) ? await admin.rpc("signer_open", { p_token_hash: hash, p_ip: clientIp(h), p_agent: (h.get("user-agent") ?? "").slice(0, 200) }) : { data: null };
  const x = e as { id: string; ref: string; status: string; title: string; email_hint: string } | null;
  const session = (await cookies()).get("mb_sign")?.value;
  const { data: doc } = x?.status === "viewed" && session ? await admin.rpc("signer_document", { p_token_hash: hash, p_session_hash: sha256(session) }) : { data: null };
  let demo: string | null = null;
  if (demoInbox() && x?.status === "viewed" && !doc) {
    const { data: env } = await admin.from("signing_envelopes").select("signer_email, signer_name, signer_legal_name").eq("id", x.id).single();
    const { data: m } = await admin.from("outbox_messages").select("body").eq("kind", "signing_code").eq("to_email", env?.signer_email ?? "").order("id", { ascending: false }).limit(1).maybeSingle();
    demo = `Signer on file: ${env?.signer_name}, ${env?.signer_legal_name}, ${env?.signer_email}.${m?.body ? ` Latest message: ${m.body}` : ""}`;
  }
  return (
    <main className="mx-auto min-h-screen max-w-3xl px-4 py-10">
      <div className="mb-8"><Logo /></div>
      <h1 className="sr-only">Sign an agreement</h1>
      {!x ? <Alert tone="amber" title="This link does not work">It may have been replaced or cancelled. Ask Merchant Bloom for a new one.</Alert>
        : x.status !== "viewed" ? <Alert tone={x.status === "completed" || x.status === "signed" ? "green" : "amber"} title={CLOSED[x.status]?.[0] ?? "Closed"}>{CLOSED[x.status]?.[1] ?? "This agreement is closed."}</Alert>
        : !doc ? <Card title={x.title} description={x.ref}><CodeStep send={sendCode.bind(null, token)} verify={verifyCode.bind(null, token)} hint={x.email_hint} demo={demo !== null} />
            {demo && <div className="mt-6"><Alert tone="blue" title="Demo mode: no e-mail is sent">{demo} A new code shows here when you ask for one.</Alert></div>}</Card>
        : <div className="space-y-6"><Card title={doc.title} description={`${doc.ref}, version ${doc.template_version}`}><p className="whitespace-pre-wrap text-sm leading-6 text-slate-800">{doc.body}</p></Card>
            <Card title="Sign"><SignForm complete={complete.bind(null, token)} decline={decline.bind(null, token)} fileName={`${doc.ref}.pdf`} /></Card></div>}
    </main>
  );
}
