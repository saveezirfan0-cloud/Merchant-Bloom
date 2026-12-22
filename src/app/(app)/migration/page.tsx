import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field } from "@/components/fields";
import { Badge, Card, PageHeader, TextLink, input } from "@/components/ui";
import { dateOnly, words } from "@/lib/format";
import { addBatch } from "./actions";
export const metadata: Metadata = { title: "Migration" };
export default async function Migrations() {
  const s = await requireRole("owner", "staff");
  const { data } = await (await createClient()).from("migration_batches").select("id, name, source, status, created_at").order("created_at", { ascending: false });
  return (<><PageHeader title="Migration" description="Move the history over month by month, run both systems side by side, and switch only when they agree." />
    <div className="grid gap-6 lg:grid-cols-3"><Card className="lg:col-span-2" padded={false}><DataTable head={["Migration", "From", "Status", "Started"]} empty="No migration started" rows={(data ?? []).map((b) => [<TextLink key="n" href={`/migration/${b.id}`}>{b.name}</TextLink>, b.source, <Badge key="s" tone={b.status === "signed_off" ? "green" : b.status === "open" ? "amber" : "gray"}>{words(b.status)}</Badge>, dateOnly(b.created_at)])} /></Card>
      {s.isOwner && <Card title="Start a migration"><ActionForm action={addBatch} submit="Start"><Field label="Name" name="name" required /><Field label="Where the history comes from" name="source" required placeholder="Spreadsheets 2024–2026" /><Field label="Notes"><textarea name="notes" rows={2} className={input} /></Field></ActionForm></Card>}</div></>);
}
