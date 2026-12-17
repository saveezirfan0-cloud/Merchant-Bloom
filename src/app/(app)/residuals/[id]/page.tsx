import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { getSession } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, PageHeader, TextLink } from "@/components/ui";
import { dateTime, money, pct, periodLabel } from "@/lib/format";
import type { Correction, ResidualRow } from "@/lib/types";
import { CorrectionForm } from "./CorrectionForm";
import { addCorrection } from "../actions";

export const metadata: Metadata = { title: "Residual line" };

export default async function ResidualDetail({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const s = await getSession();
  const supabase = await createClient();

  const { data: line } = await supabase.from("residuals_view").select("*").eq("id", id).maybeSingle<ResidualRow>();
  if (!line) notFound();

  const { data: corrRaw } = await supabase.from("residual_corrections").select("*").eq("residual_line_id", id).order("id", { ascending: true });
  const corrections = (corrRaw ?? []) as Correction[];
  const authorIds = [...new Set(corrections.map((c) => c.created_by).filter(Boolean))] as string[];
  const authors = new Map<string, string>();
  if (s.isStaff && authorIds.length) {
    const { data } = await supabase.from("profiles").select("id, full_name, email").in("id", authorIds);
    (data ?? []).forEach((p: { id: string; full_name: string | null; email: string }) => authors.set(p.id, p.full_name ?? p.email));
  }
  const author = (id: string | null) => (id ? authors.get(id) ?? "Merchant Bloom staff" : "System");
  const delta = Number(line.current_amount) - Number(line.original_amount);

  return (
    <>
      <PageHeader eyebrow={<TextLink href={`/residuals?period=${line.period.slice(0, 7)}`}>← Residuals · {periodLabel(line.period)}</TextLink>}
        title={`${line.dba_name} · ${periodLabel(line.period)}`}
        description={<>MID <span className="font-mono">{line.mid}</span> · {line.processor} · <TextLink href={`/merchants/${line.merchant_id}`}>Merchant profile</TextLink></>} />

      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          <div className="grid gap-4 sm:grid-cols-3">
            <div className="rounded-xl border border-slate-200 bg-white p-5 shadow-sm">
              <div className="text-xs font-medium uppercase tracking-wide text-slate-500">Original (as imported)</div>
              <div className="mt-2 text-2xl font-semibold tabular-nums">{money(line.original_amount)}</div>
              <div className="mt-1 text-xs text-slate-500">Locked — never overwritten</div>
            </div>
            <div className="rounded-xl border border-emerald-200 bg-emerald-50/60 p-5 shadow-sm">
              <div className="text-xs font-medium uppercase tracking-wide text-emerald-800">Current amount</div>
              <div className="mt-2 text-2xl font-semibold tabular-nums">{money(line.current_amount)}</div>
              <div className="mt-1 text-xs text-slate-500">{line.correction_count ? `${delta >= 0 ? "+" : ""}${money(delta)} vs original` : "No corrections"}</div>
            </div>
            <div className="rounded-xl border border-slate-200 bg-white p-5 shadow-sm">
              <div className="text-xs font-medium uppercase tracking-wide text-slate-500">{s.isIso ? "Your payout" : "ISO payout"}</div>
              <div className="mt-2 text-2xl font-semibold tabular-nums">{money(line.iso_payout)}</div>
              <div className="mt-1 text-xs text-slate-500">{pct(line.split_pct)} of current{s.isStaff ? ` · house ${money(line.house_net)}` : ""}</div>
            </div>
          </div>

          <Card title="History" description="Every change is a new entry. Nothing on this page can be edited or deleted.">
            <ol className="relative space-y-6 border-l border-slate-200 pl-6">
              <li>
                <span className="absolute -left-[5px] mt-1.5 h-2.5 w-2.5 rounded-full bg-slate-400" />
                <div className="flex flex-wrap items-center gap-2 text-sm">
                  <span className="font-medium text-slate-900">Imported {money(line.original_amount)}</span>
                  <Badge>original</Badge>
                </div>
                <div className="mt-0.5 text-xs text-slate-500">{dateTime(line.created_at)} · {line.processor} file{s.isStaff && <> · <TextLink href={`/imports/${line.import_id}`}>view import</TextLink></>}</div>
              </li>
              {corrections.map((c, i) => (
                <li key={c.id}>
                  <span className={`absolute -left-[5px] mt-1.5 h-2.5 w-2.5 rounded-full ${i === corrections.length - 1 ? "bg-emerald-500" : "bg-amber-400"}`} />
                  <div className="flex flex-wrap items-center gap-2 text-sm">
                    <span className="text-slate-400 line-through">{money(c.previous_amount)}</span>
                    <span>→</span>
                    <span className="font-medium text-slate-900">{money(c.corrected_amount)}</span>
                    <Badge tone={i === corrections.length - 1 ? "green" : "amber"}>{i === corrections.length - 1 ? "current" : "superseded"}</Badge>
                  </div>
                  <p className="mt-1 text-sm text-slate-700">&ldquo;{c.reason}&rdquo;</p>
                  <div className="mt-0.5 text-xs text-slate-500">{dateTime(c.created_at)} · {author(c.created_by)}</div>
                </li>
              ))}
            </ol>
          </Card>
        </div>

        <div className="space-y-6">
          {s.isStaff ? (
            <Card title="Record a correction" description="Adds a new entry; the original stays as imported.">
              <CorrectionForm action={addCorrection.bind(null, id)} current={Number(line.current_amount)} />
            </Card>
          ) : (
            <Card title="Questions about this amount?">
              <p className="text-sm text-slate-600">Partner accounts are read-only. Contact Merchant Bloom staff and quote MID <span className="font-mono">{line.mid}</span>, {periodLabel(line.period)}.</p>
            </Card>
          )}
          <Card title="Line details">
            <dl className="space-y-2 text-sm">
              {([["Volume", money(line.volume)], ["Transactions", line.transactions ?? "—"], ["ISO partner", line.iso_partner_name ?? "Unassigned"], ["Split at import", pct(line.split_pct)]] as const).map(([k, v]) => (
                <div key={k} className="flex justify-between"><dt className="text-slate-500">{k}</dt><dd className="font-medium">{v}</dd></div>
              ))}
            </dl>
          </Card>
        </div>
      </div>
    </>
  );
}
