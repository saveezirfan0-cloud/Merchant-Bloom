import "server-only";
import type { SupabaseClient } from "@supabase/supabase-js";

/** Real e-mail goes out only when all three are set. Otherwise every message is recorded as "simulated". */
export const mailLive = () => process.env.MAIL_LIVE === "true" && Boolean(process.env.RESEND_API_KEY) && Boolean(process.env.MAIL_FROM);
/** Demo only: shows the signer the message they would have received. Off as soon as real mail is on. */
export const demoInbox = () => process.env.NEXT_PUBLIC_DEMO_MODE === "true" && !mailLive();

async function send(to: string, subject: string, text: string, key: string) {
  const r = await fetch("https://api.resend.com/emails", {
    method: "POST", signal: AbortSignal.timeout(10_000),
    headers: { Authorization: `Bearer ${process.env.RESEND_API_KEY}`, "Content-Type": "application/json", "Idempotency-Key": key },
    body: JSON.stringify({ from: process.env.MAIL_FROM, to: [to], subject, text }),
  });
  if (!r.ok) throw new Error(`Mail service answered ${r.status}`);
}

/** Sends what is waiting. Codes and links are wiped from the database once dispatched. */
export async function dispatchOutbox(admin: SupabaseClient, limit = 50) {
  const { data } = await admin.from("outbox_messages").select("id, to_email, subject, body, secret, attempts").eq("status", "queued").lt("attempts", 5).order("id").limit(limit);
  let sent = 0, failed = 0;
  for (const m of data ?? []) {
    // Claim first, so two runs at once never send the same message twice.
    const { data: claimed } = await admin.from("outbox_messages").update({ attempts: m.attempts + 1 }).eq("id", m.id).eq("attempts", m.attempts).eq("status", "queued").select("id");
    if (!claimed?.length) continue;
    try {
      const live = mailLive();
      if (live) await send(m.to_email, m.subject, m.body ?? "", `mb-${m.id}`);
      await admin.from("outbox_messages").update({ status: live ? "sent" : "simulated", sent_at: new Date().toISOString(), error: null,
        ...(m.secret && !demoInbox() ? { body: null } : {}) }).eq("id", m.id);
      sent++;
    } catch (e) {
      failed++;
      await admin.from("outbox_messages").update({ error: e instanceof Error ? e.message.slice(0, 300) : "failed", ...(m.attempts + 1 >= 5 ? { status: "failed" } : {}) }).eq("id", m.id);
    }
  }
  return { sent, failed };
}
