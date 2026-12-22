import type { Metadata } from "next";
import { notFound, redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { askQuestion } from "../../questions/actions";
import { Badge, Card, PageHeader, TextLink, button, input } from "@/components/ui";
import { dateTime, money, pct, periodLabel } from "@/lib/format";
import type { Correction, CorrectionRequest, ResidualRow } from "@/lib/types";
import { lineTypeLabel } from "@/lib/csv";
import { DecisionForm } from "@/components/DecisionForm";
import { CorrectionForm } from "./CorrectionForm";
import { addCorrection, cancelCorrection, decideCorrection } from "../actions";

export const metadata: Metadata = { title: "Residual line" };

export default async function ResidualDetail({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const s = await requireRole("owner", "staff", "iso");
  if (s.isReferral) redirect("/referrals");
  const supabase = await createClient();

  const { data: line } = await supabase.from("residuals_view").select("*").eq("id", id).maybeSingle<ResidualRow>();
  if (!line) notFound();

  const [{ data: corrRaw }, { data: reqRaw }] = await Promise.all([
    supabase.from("residual_corrections").select("*").eq("residual_line_id", id).order("id", { ascending: true }),
    // Staff-only table: RLS returns nothing for ISO users.
    s.isStaff
      ? supabase.from("correction_requests").select("*").eq("residual_line_id", id).order("id", { ascending: false })
      : Promise.resolve({ data: [] }),
  ]);
  const corrections = (corrRaw ?? []) as Correction[];
  const requests = (reqRaw ?? []) as CorrectionRequest[];
  const pending = requests.find((r) => r.status === "pending") ?? null;
  const requestByCorrection = new Map(requests.filter((r) => r.correction_id).map((r) => [r.correction_id!, r]));
  const closedRequests = requests.filter((r) => r.status === "rejected" || r.status === "cancelled");
  const authorIds = [...new Set([
    ...corrections.map((c) => c.created_by),
    ...requests.flatMap((r) => [r.requested_by, r.decided_by]),
  ].filter(Boolean))] as string[];
  const authors = new Map<string, string>();
  if (s.isStaff && authorIds.length) {
    const { data } = await supabase.from("profiles").select("id, full_name, email").in("id", authorIds);
    (data ?? []).forEach((p: { id: string; full_name: string | null; email: string }) => authors.set(p.id, p.full_name ?? p.email));
  }
  const author = (id: string | null) => (id ? authors.get(id) ?? "Merchant Bloom staff" : "System");
  const { data: questions } = await supabase.from("line_questions").select("id, question, asked_at, answer, answered_at").eq("residual_line_id", id).order("id", { ascending: false });
  const delta = Number(line.current_amount) - Number(line.original_amount);

  return (
    <>
      <PageHeader eyebrow={<TextLink href={`/residuals?period=${line.period.slice(0, 7)}`}>← Residuals · {periodLabel(line.period)}</TextLink>}
        title={`${line.dba_name} · ${periodLabel(line.period)}${line.line_type !== "residual" ? ` · ${lineTypeLabel(line.line_type)}` : ""}`}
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
                  <div className="mt-0.5 text-xs text-slate-500">
                    {dateTime(c.created_at)} · {requestByCorrection.get(c.id)
                      ? <>proposed by {author(requestByCorrection.get(c.id)!.requested_by)} · approved by {author(c.created_by)}</>
                      : author(c.created_by)}
                    {requestByCorrection.get(c.id)?.decision_note && <> · &ldquo;{requestByCorrection.get(c.id)!.decision_note}&rdquo;</>}
                  </div>
                </li>
              ))}
            </ol>
          </Card>
        </div>

        <div className="space-y-6">
          {pending && (
            <Card title="Waiting for owner approval">
              <div className="space-y-3 text-sm">
                <div className="flex items-center gap-2">
                  <span className="text-slate-400 line-through">{money(pending.amount_at_request)}</span><span>→</span>
                  <span className="font-semibold text-slate-900">{money(pending.proposed_amount)}</span>
                  <Badge tone="amber">pending</Badge>
                </div>
                <p className="text-slate-700">&ldquo;{pending.reason}&rdquo;</p>
                <p className="text-xs text-slate-500">Proposed by {author(pending.requested_by)} · {dateTime(pending.requested_at)}. The current amount and payout are unchanged until approved.</p>
                {s.isOwner && <DecisionForm action={decideCorrection.bind(null, pending.id, id)} />}
                {!s.isOwner && pending.requested_by === s.userId && (
                  <form action={cancelCorrection.bind(null, pending.id, id)}><button className={button("secondary")}>Withdraw proposal</button></form>
                )}
              </div>
            </Card>
          )}
          {s.isStaff && !pending && (
            <Card title={s.isOwner ? "Record a correction" : "Propose a correction"}
              description={s.isOwner ? "Adds a new entry; the original stays as imported." : "The owner approves it before anything changes."}>
              <CorrectionForm action={addCorrection.bind(null, id)} current={Number(line.current_amount)} mode={s.isOwner ? "record" : "propose"} />
            </Card>
          )}
          {s.isStaff && closedRequests.length > 0 && (
            <Card title="Proposals not applied">
              <ul className="space-y-3 text-sm">
                {closedRequests.map((r) => (
                  <li key={r.id}>
                    <div className="flex items-center gap-2"><span className="font-medium">{money(r.proposed_amount)}</span>
                      <Badge tone={r.status === "rejected" ? "red" : "gray"}>{r.status}</Badge></div>
                    <p className="text-slate-600">&ldquo;{r.reason}&rdquo; · {author(r.requested_by)}</p>
                    {r.decision_note && <p className="text-xs text-slate-500">Owner: &ldquo;{r.decision_note}&rdquo;</p>}
                  </li>
                ))}
              </ul>
            </Card>
          )}
          {s.isIso && (
            <Card title="Questions about this amount?" description="Goes to the Merchant Bloom team. The answer appears on this page.">
              <ActionForm action={askQuestion.bind(null, id)} submit="Send question" variant="secondary"><textarea name="question" required minLength={5} rows={3} aria-label="Your question" className={input} /></ActionForm>
            </Card>
          )}
          {!!questions?.length && (
            <Card title="Questions and answers"><ul className="space-y-3 text-sm">{questions.map((q) => (
              <li key={q.id}><p className="text-slate-900">{q.question}</p><p className={q.answer ? "mt-1 text-slate-600" : "mt-1 text-slate-400"}>{q.answer ?? "Waiting for an answer"}</p><p className="text-xs text-slate-400">{dateTime(q.answered_at ?? q.asked_at)}</p></li>))}</ul></Card>
          )}
          <Card title="Line details">
            <dl className="space-y-2 text-sm">
              {([["Line type", lineTypeLabel(line.line_type)], ["Volume", money(line.volume)], ["Transactions", line.transactions ?? "—"], ["ISO partner", line.iso_partner_name ?? "Unassigned"], ["Split at import", pct(line.split_pct)]] as const).map(([k, v]) => (
                <div key={k} className="flex justify-between"><dt className="text-slate-500">{k}</dt><dd className="font-medium">{v}</dd></div>
              ))}
            </dl>
          </Card>
        </div>
      </div>
    </>
  );
}
