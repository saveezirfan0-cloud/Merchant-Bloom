import type { Metadata } from "next";
import { refuse, requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Muted } from "@/components/fields";
import { Badge, Card, PageHeader, TextLink } from "@/components/ui";
import { dateOnly, dateTime, money } from "@/lib/format";
import { BRANDS, CARDS, FEES, MODELS, TIERS } from "@/lib/lists";
import { programOptions } from "@/lib/people";
import { today } from "@/lib/time";
import { approveSchedule } from "../actions";
import { ScheduleForm, type Line, type Schedule } from "../ScheduleForm";

export const metadata: Metadata = { title: "Rate schedule" };
const L = (list: readonly (readonly [string, string])[], v: string) => list.find((x) => x[0] === v)?.[1] ?? v;

export default async function RatePage({ params }: { params: Promise<{ id: string }> }) {
  const s = await requireRole("owner", "staff"), { id } = await params, sb = await createClient();
  const { data: r } = /^[0-9a-f-]{36}$/.test(id) ? await sb.from("rate_schedules").select("*").eq("id", id).maybeSingle() : { data: null };
  if (!r) return refuse();
  const [{ data }, programs] = await Promise.all([sb.from("rate_lines").select("*").eq("schedule_id", id).order("id"), programOptions()]), lines = (data ?? []) as Line[], day = today();
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/rates">← Rates</TextLink>} title={`${r.name}, version ${r.version}`} description={<>{programs.find((p) => p.id === r.program_id)?.label ?? "Program"} · {r.side === "buy" ? "buy rates" : "merchant rates"} · {L(MODELS, r.model)} <Badge tone={r.status === "approved" ? "green" : r.status === "draft" ? "amber" : "gray"}>{r.status}</Badge></>} />
      <div className="space-y-6">
        <Card title="Fees" description={`From ${dateOnly(r.effective_from)}${r.effective_to ? ` to ${dateOnly(r.effective_to)}` : ""}. Source: ${r.source_ref}, ${dateOnly(r.source_date)}.${r.approved_at ? ` Approved ${dateTime(r.approved_at)}.` : ""}`} padded={false} action={s.isOwner && r.status === "draft" ? <ActionForm action={approveSchedule.bind(null, id)} submit="Approve" /> : undefined}>
          <DataTable head={["Fee", "Applies to", ">%", ">Amount", ""]} rows={lines.map((l) => [L(FEES, l.fee), <Muted key="a">{[l.brand !== "any" && L(BRANDS, l.brand), l.card !== "any" && L(CARDS, l.card), l.tier !== "any" && L(TIERS, l.tier)].filter(Boolean).join(", ") || "Everything"}</Muted>, l.state === "known" ? l.pct ?? "—" : "", l.state === "known" ? (l.amount == null ? "—" : Number(l.amount) < 1 ? `$${l.amount}` : money(l.amount)) : "",
            l.state === "unknown" ? <Badge key="s" tone="amber">not known</Badge> : l.state === "not_applicable" ? <Badge key="s">not charged</Badge> : l.waived_until ? <Badge key="s" tone={l.waived_until < day ? "red" : "blue"}>{l.waived_until < day ? "waiver ended" : "waived until"} {dateOnly(l.waived_until)}</Badge> : null])} /></Card>
        {s.isOwner && r.status !== "superseded" && <Card title={r.status === "draft" ? "Edit the draft" : "Start a new version"}><ScheduleForm key={r.status} schedule={r as Schedule} lines={lines} programs={[]} day={day} /></Card>}
      </div>
    </>
  );
}
