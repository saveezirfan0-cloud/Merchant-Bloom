import type { ReactNode } from "react";
import { ActionForm } from "@/components/ActionForm";
import { Check, DataTable, Field, Muted, Select } from "@/components/fields";
import { Badge, Card, TextLink } from "@/components/ui";
import { dateTime, periodLabel } from "@/lib/format";
import { feedKeyName, feedMissing, type Feed } from "@/lib/server/feeds";
import { fetchNow, saveFeed, testConnection } from "./actions";

export type FeedRow = { program_id: string; ready: boolean; set_up: boolean; enabled: boolean; status: string | null; problem: string | null; running: boolean; last_ok_at: string | null; last_ok_period: string | null; next_try_at: string | null; last_message: string | null; last_import_id: string | null };
export type FeedSettings = Omit<Feed, "period" | "run"> & { enabled: boolean; every_hours: number };
type Program = { program_id: string; processor: string; program: string; api_status: string; fallback: string | null };

const STATUS: Record<string, [string, "green" | "amber" | "red" | "gray"]> = { new: ["not tried yet", "gray"], ok: ["working", "green"], limited: ["asked to wait", "amber"], failing: ["no answer", "amber"], expired: ["access refused", "red"], held: ["on hold", "red"] };
const COLUMNS = [["mid", "MID"], ["amount", "Residual amount"], ["source_line_id", "Line ID"], ["dba_name", "DBA name"], ["volume", "Volume"], ["transactions", "Transactions"], ["line_type", "Line type"], ["period", "Month"], ["earned_at", "Earning date"]] as const;

/** Statements that come in by processor API, next to the file route. */
export function FeedCard({ programs, feeds, settings, isOwner, isPrivateOwner }: { programs: Program[]; feeds: FeedRow[]; settings: FeedSettings[]; isOwner: boolean; isPrivateOwner: boolean }) {
  const now = new Date(), lastMonth = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - 1, 1)).toISOString().slice(0, 7);
  const shown = programs.flatMap((p) => { const f = feeds.find((x) => x.program_id === p.program_id); return f ? [{ p, f, c: settings.find((x) => x.program_id === p.program_id) }] : []; });
  const state = ({ p, f, c }: (typeof shown)[number]): ReactNode => {
    if (!f.ready) return <><Badge tone="gray">waiting</Badge><Muted>{p.api_status === "refused" ? "The processor said no." : "Waiting for the processor's written access."} Statements come in by file.</Muted></>;
    if (!f.set_up) return <><Badge tone="amber">not set up</Badge><Muted>Access is confirmed. The designated owner enters the settings.</Muted></>;
    const [label, tone] = STATUS[f.status ?? "new"] ?? STATUS.new, missing = c ? feedMissing(p.program_id, c.url) : [];
    return <><Badge tone={tone}>{label}</Badge> {f.running && <Badge tone="blue">reading now</Badge>} {!f.enabled && <Badge>schedule off</Badge>}
      {(f.problem ?? f.last_message) && <Muted>{f.problem ?? f.last_message}</Muted>}
      {f.problem && p.fallback && <Muted>Until it works: {p.fallback}</Muted>}
      {!!missing.length && <Muted>Missing on the server: <span className="break-all font-mono">{missing.join(", ")}</span></Muted>}</>;
  };
  return (
    <Card className="mt-6" title="Statements by API" description="Needs the processor's written access first. Rows that come in this way are checked, held and approved like an uploaded file. Nothing is published on its own." padded={false}>
      <DataTable head={["Program", "State", "Last good pull", ...(isOwner ? [""] : [])]} empty="No programs yet" rowKeys={shown.map((x) => x.p.program_id)} rows={shown.map((x) => { const { p, f, c } = x; return [
        <><span className="font-medium text-slate-900">{p.processor}</span><Muted>{p.program}</Muted></>,
        state(x),
        <>{f.last_ok_at ? dateTime(f.last_ok_at) : "None yet"}{f.last_ok_period && <Muted>{periodLabel(f.last_ok_period)}</Muted>}{f.last_import_id && <Muted><TextLink href={`/imports/${f.last_import_id}`}>Open the import</TextLink></Muted>}{f.enabled && f.ready && f.next_try_at && <Muted>next try {dateTime(f.next_try_at)}</Muted>}</>,
        ...(isOwner ? [<div key="a" className="space-y-3">
          {f.ready && f.set_up && <ActionForm action={fetchNow.bind(null, p.program_id)} submit="Fetch now" variant="secondary" inline resetOnOk={false}><Field label="Month" type="month" name="period" required defaultValue={lastMonth} /></ActionForm>}
          {isPrivateOwner && f.ready && f.set_up && <ActionForm action={testConnection.bind(null, p.program_id)} submit="Test connection" variant="ghost" />}
          {isPrivateOwner && <details className="text-sm"><summary className="cursor-pointer text-emerald-700">Settings</summary><div className="mt-2 w-72"><ActionForm action={saveFeed.bind(null, p.program_id)} submit="Save settings" variant="secondary" resetOnOk={false}>
            <Muted>The key itself never goes in here. It is kept on the server as <span className="break-all font-mono">{feedKeyName(p.program_id)}</span>.</Muted>
            <Field label="Address" name="url" type="url" required placeholder="https://api.example.com/residuals" defaultValue={c?.url ?? ""} />
            <Field label="How the key is sent"><Select name="auth" options={[["bearer", "Bearer token"], ["header", "In a header"], ["basic", "User name and password"]]} defaultValue={c?.auth ?? "bearer"} /></Field>
            <Field label="Header name" name="auth_header" hint="Only for a key in a header" defaultValue={c?.auth_header ?? ""} />
            <Field label="Answer"><Select name="body" options={[["json", "JSON"], ["csv", "CSV"]]} defaultValue={c?.body ?? "json"} /></Field>
            <Field label="Where the list of rows is" name="rows_path" hint="JSON only, such as data.items. Empty when the answer is the list." defaultValue={c?.rows_path ?? ""} />
            <Field label="Name of the month setting" name="period_param" required defaultValue={c?.period_param ?? ""} />
            <Field label="Month is written as"><Select name="period_format" options={[["YYYY-MM", "2026-11"], ["YYYYMM", "202611"], ["YYYY-MM-DD", "2026-11-01"], ["MM/YYYY", "11/2026"]]} defaultValue={c?.period_format ?? "YYYY-MM"} /></Field>
            <Field label="Pages"><Select name="paging" options={[["none", "One answer"], ["page", "Page number"], ["cursor", "Next-page mark"]]} defaultValue={c?.paging ?? "none"} /></Field>
            <Field label="Name of the page setting" name="page_param" hint="Only with pages" defaultValue={c?.page_param ?? ""} />
            <Field label="Field with the next-page mark" name="cursor_path" hint="Only with a next-page mark" defaultValue={c?.cursor_path ?? ""} />
            <Muted>The processor&apos;s name for each column. MID and amount are needed. A line ID is strongly advised.</Muted>
            {COLUMNS.map(([k, l]) => <Field key={k} label={l} name={`f_${k}`} required={k === "mid" || k === "amount"} defaultValue={c?.fields[k] ?? ""} />)}
            <Field label="Amounts are in"><Select name="amount_unit" options={["dollars", "cents"]} defaultValue={c?.amount_unit ?? "dollars"} /></Field>
            <Field label="Read again every (hours)" type="number" name="every_hours" min={1} max={168} defaultValue={c?.every_hours ?? 24} />
            <Check name="enabled" defaultChecked={c?.enabled}>Read on schedule</Check>
          </ActionForm></div></details>}
        </div>] : [])]; })} />
    </Card>
  );
}
