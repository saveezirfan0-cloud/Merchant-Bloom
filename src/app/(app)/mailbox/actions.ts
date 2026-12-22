"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { type FormState, opt, revalidate, str } from "@/lib/form";
import { demoInbox } from "@/lib/server/mailer";
import { pollMailboxes } from "@/lib/server/mailbox";
import { allowRate } from "@/lib/audit";

export async function addMailbox(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const provider = str(fd, "provider");
  if (provider === "demo" && !demoInbox()) return { error: "The sample mailbox works in the demo only." };
  const { error } = await (await createClient()).from("mailbox_accounts").insert({ address: str(fd, "address", 200).toLowerCase(), provider, assigned_to: opt(fd, "assigned_to"), backup_to: opt(fd, "backup_to") });
  if (error) return { error: error.code === "23505" ? "That mailbox is already listed." : error.message };
  revalidate("/mailbox");
  return { ok: "Mailbox added." };
}
export async function updateMailbox(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const { error } = await (await createClient()).from("mailbox_accounts").update({ enabled: fd.get("enabled") === "on", assigned_to: opt(fd, "assigned_to"), backup_to: opt(fd, "backup_to") }).eq("id", id);
  if (error) return { error: error.message };
  revalidate("/mailbox");
  return { ok: "Saved." };
}
export async function pollNow(_p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  if (!(await allowRate(await createClient(), "poll", 6, 300))) return { error: "Checked a moment ago. Wait a few minutes." };
  try {
    const r = await pollMailboxes(createAdminClient(), true);
    revalidate("/mailbox", "/cases");
    const bad = r.find((x) => typeof x.error === "string");
    if (bad) return { error: `A mailbox could not be read: ${bad.error as string}` };
    return { ok: r.length ? "Checked. New messages, if any, are in Cases." : "No mailbox is switched on." };
  } catch (e) { return { error: e instanceof Error ? e.message : "The check failed." }; }
}
/** Demo only: a made-up message goes through the same intake as a real one. */
export async function sampleMessage(accountId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  if (!demoInbox()) return { error: "Sample messages work in the demo only." };
  const sb = await createClient();
  const { data: acct } = await sb.from("mailbox_accounts").select("id, provider").eq("id", accountId).maybeSingle();
  if (acct?.provider !== "demo") return { error: "Use the sample mailbox." };
  const id = str(fd, "message_id", 100) || `demo-${Date.now()}`;
  const { error } = await createAdminClient().rpc("ingest_mail", { p_account_id: accountId, p_checkpoint: id,
    p_messages: [{ message_id: id, thread_key: str(fd, "thread_key", 100) || id, from_email: str(fd, "from_email", 200).toLowerCase(), from_name: opt(fd, "from_name", 200), subject: str(fd, "subject", 300), body: str(fd, "body", 5000), received_at: new Date().toISOString() }] });
  if (error) return { error: error.message };
  revalidate("/mailbox", "/cases");
  return { ok: "Received." };
}
