import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, TextLink, input } from "@/components/ui";
import { dateTime } from "@/lib/format";
import { team } from "@/lib/people";
import { demoInbox } from "@/lib/server/mailer";
import { addMailbox, pollNow, sampleMessage, updateMailbox } from "./actions";

export const metadata: Metadata = { title: "Mailbox" };

export default async function Mailbox() {
  const s = await requireRole("owner", "staff");
  const sb = await createClient(); const demo = demoInbox();
  const [{ data: accounts }, { data: messages }, people] = await Promise.all([
    sb.from("mailbox_accounts").select("*").order("address"),
    sb.from("mailbox_messages").select("id, from_email, from_name, subject, received_at, match_status, case_id, merchants(dba_name)").order("received_at", { ascending: false }).limit(100), team()]);
  const sample = accounts?.find((a) => a.provider === "demo" && a.enabled);
  return (
    <>
      <PageHeader title="Mailbox" description="Support mail becomes a case with an owner. Mailboxes are read-only: nothing is sent, moved or deleted there." actions={<ActionForm action={pollNow} submit="Check now" variant="secondary" />} />
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          {(accounts ?? []).filter((a) => a.consecutive_failures > 0).map((a) => <Alert key={a.id} tone="red" title={`${a.address} has not been read since ${dateTime(a.last_success_at)}`}>{a.last_error}. New mail is picked up from the last checkpoint once access works again.</Alert>)}
          <Card title="Messages" padded={false}><DataTable head={["Received", "From", "Subject", "Sender check"]} empty="No messages yet" rows={(messages ?? []).map((m) => [
            dateTime(m.received_at), <>{m.from_name || m.from_email}<Muted>{(m.merchants as unknown as { dba_name: string } | null)?.dba_name ?? m.from_email}</Muted></>,
            m.case_id ? <TextLink key="s" href={`/cases/${m.case_id}`}>{m.subject}</TextLink> : m.subject,
            <Badge key="b" tone={m.match_status === "matched" ? "green" : "amber"}>{m.match_status === "matched" ? "verified" : m.match_status}</Badge>])} /></Card>
        </div>
        <div className="space-y-6">
          {(accounts ?? []).map((a) => <Card key={a.id} title={a.address} description={a.provider === "demo" ? "Sample mailbox" : a.provider === "gmail" ? "Google Workspace" : "Microsoft 365"} action={<Badge tone={a.revoked_at || a.consecutive_failures ? "red" : a.enabled ? "green" : "gray"}>{a.revoked_at ? "access revoked" : a.enabled ? "on" : "off"}</Badge>}>
            <Muted>Last read {dateTime(a.last_success_at)}</Muted>
            {s.isOwner ? <ActionForm action={updateMailbox.bind(null, a.id)} submit="Save" variant="secondary" resetOnOk={false} className="mt-3"><Field label="New cases go to"><Select name="assigned_to" options={people.options} empty="Default owner" defaultValue={a.assigned_to} /></Field><Field label="Backup"><Select name="backup_to" options={people.options} empty="Default" defaultValue={a.backup_to} /></Field><Check name="enabled" defaultChecked={a.enabled}>Read this mailbox</Check></ActionForm> : <p className="mt-2 text-sm">Cases go to {people.name(a.assigned_to)}</p>}
          </Card>)}
          {s.isOwner && <Card title="Add a mailbox" description="Access is granted in Google or Microsoft by your administrator, read-only."><ActionForm action={addMailbox} submit="Add">
            <Field label="Address" type="email" name="address" required /><Field label="Provider"><Select name="provider" options={[["gmail", "Google Workspace"], ["microsoft", "Microsoft 365"], ...(demo ? [["demo", "Sample mailbox"] as const] : [])]} /></Field>
            <Field label="New cases go to"><Select name="assigned_to" options={people.options} empty="Default owner" /></Field><Field label="Backup"><Select name="backup_to" options={people.options} empty="Default" /></Field></ActionForm></Card>}
          {demo && sample && <Card title="Send a sample message" description="Demo only. Uses the same intake as real mail."><ActionForm action={sampleMessage.bind(null, sample.id)} submit="Receive message" variant="secondary">
            <Field label="From" type="email" name="from_email" required /><Field label="Subject" name="subject" required /><Field label="Message"><textarea name="body" rows={3} required className={input} /></Field><Field label="Message ID" name="message_id" hint="Repeat an ID to see that a message is never taken twice." />
          </ActionForm></Card>}
        </div>
      </div>
    </>
  );
}
