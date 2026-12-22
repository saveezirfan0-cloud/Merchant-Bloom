import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Alert, Badge, Card, EmptyState, PageHeader, TextLink, input, table } from "@/components/ui";
import { dateTime, exceptionLabel, money, periodLabel } from "@/lib/format";
import { allocatePeriod, approveLayoutFromException, decideAmbiguous, publishPeriod, resolveException } from "./actions";

export const metadata: Metadata = { title: "Exceptions" };

type Ex = { id: number; processor_id: string; period: string; import_id: string | null; residual_line_id: string | null; merchant_id: string | null;
  mid: string | null; kind: string; amount: number | null; details: Record<string, unknown>; status: string; resolution: string | null; note: string | null; created_at: string; resolved_at: string | null };

const actionsFor: Record<string, [string, string][]> = {
  unknown_account: [["link", "Link to account"], ["exclude", "Exclude for good"]],
  ambiguous_account: [["link", "Link to account"], ["exclude", "Exclude for good"]],
  missing_assignment: [["recheck", "Recheck after assigning"], ["house", "Accept as house income"], ["exclude", "Exclude"]],
  zero_split: [["recheck", "Recheck after fixing split"], ["house", "Confirm zero (house keeps all)"], ["exclude", "Exclude"]],
  partial_month: [["recheck", "Release and test again"], ["exclude", "Exclude from allocation"]],
  fixed_shortfall: [["recheck", "Recheck after fixing the rule"], ["exclude", "Exclude from allocation"]],
  missing_terms: [["recheck", "Recheck after recording terms"], ["exclude", "Exclude from allocation"]],
  missing_row: [["acknowledge", "Acknowledge"]],
  missing_expected_mid: [["acknowledge", "Acknowledge"]],
  layout_change: [["acknowledge", "Dismiss (file not used)"]],
};

export default async function ExceptionsPage({ searchParams }: { searchParams: Promise<{ closed?: string }> }) {
  const s = await requireRole("owner", "staff");
  const sp = await searchParams;
  const supabase = await createClient();
  let q = supabase.from("statement_exceptions").select("*").order("period", { ascending: false }).order("id").limit(1000);
  q = sp.closed ? q.neq("status", "open") : q.eq("status", "open");
  const [{ data }, { data: procs }, { data: merchants }, { data: months }] = await Promise.all([
    q,
    supabase.from("processors").select("id, name"),
    supabase.from("merchants").select("id, mid, dba_name, processor_id").order("dba_name").limit(5000),
    supabase.from("residual_lines").select("processor_id, period").is("published_at", null).eq("voided", false).limit(5000),
  ]);
  const exs = (data ?? []) as Ex[];
  const pname = (id: string) => (procs ?? []).find((p) => p.id === id)?.name ?? "Processor";
  const groups = new Map<string, Ex[]>();
  for (const e of exs) groups.set(`${e.processor_id}|${e.period}`, [...(groups.get(`${e.processor_id}|${e.period}`) ?? []), e]);
  // Months with unpublished lines, even when they have no open exception.
  for (const m of months ?? []) if (!groups.has(`${m.processor_id}|${m.period}`) && !sp.closed) groups.set(`${m.processor_id}|${m.period}`, []);
  const blockers = new Map<string, { open_exceptions: number; unresolved_amount: number; pending_revisions: number; unpublished_lines: number }>();
  await Promise.all([...groups.keys()].map(async (k) => {
    const [pid, period] = k.split("|");
    const { data: b } = await supabase.rpc("period_blockers", { p_processor_id: pid, p_period: period });
    if (b) blockers.set(k, b);
  }));

  return (
    <>
      <PageHeader title="Exception queue"
        description="Anything a file could not settle on its own is held here: unknown or ambiguous accounts, missing assignments, zero splits, missing rows or accounts, changed layouts. Held dollars stay out of company income and partner statements, and a month can't be published to partners until its queue is clear."
        actions={<TextLink href={sp.closed ? "/exceptions" : "/exceptions?closed=1"}>{sp.closed ? "Open items" : "Resolved history"}</TextLink>} />
      {groups.size === 0 && <Card><EmptyState title={sp.closed ? "Nothing resolved yet" : "Nothing waiting"}>Every imported month is clear.</EmptyState></Card>}
      <div className="space-y-6">
        {[...groups.entries()].map(([k, list]) => {
          const [pid, period] = k.split("|");
          const b = blockers.get(k);
          const accounts = (merchants ?? []).filter((m) => m.processor_id === pid);
          return (
            <Card key={k} padded={false} title={`${pname(pid)} · ${periodLabel(period)}`}
              description={b && <>{b.open_exceptions} open · {money(b.unresolved_amount)} unresolved · {b.pending_revisions} revision(s) waiting · {b.unpublished_lines} line(s) not yet published</>}
              action={s.isOwner && !sp.closed && b && (
                <div className="flex gap-2">
                  <ActionForm action={allocatePeriod.bind(null, pid, period)} submit="Apply split rules" variant="secondary" />
                  {b.open_exceptions === 0 && b.pending_revisions === 0 && b.unpublished_lines > 0
                    ? <ActionForm action={publishPeriod.bind(null, pid, period)} submit="Publish to partners" confirm="Partners will see these lines. Continue?" />
                    : <span className="self-center text-xs text-slate-500">{b.unpublished_lines > 0 ? "Clear the queue to publish" : "Published"}</span>}
                </div>
              )}>
              {list.length > 0 && (
                <table className={table.table + " w-full"}>
                  <thead><tr><th className={table.th}>Issue</th><th className={table.th}>Account</th><th className={table.thRight}>Amount</th><th className={table.th}>{sp.closed ? "Decision" : "Action"}</th></tr></thead>
                  <tbody>{list.map((e) => (
                    <tr key={e.id} className="align-top">
                      <td className={table.td}><Badge tone={["missing_row", "missing_expected_mid"].includes(e.kind) ? "blue" : "amber"}>{exceptionLabel[e.kind] ?? e.kind}</Badge>
                        <div className="mt-1 text-xs text-slate-500">{dateTime(e.created_at)}{e.import_id && <> · <TextLink href={`/imports/${e.import_id}`}>file</TextLink></>}</div></td>
                      <td className={table.td}>{e.merchant_id ? <TextLink href={`/merchants/${e.merchant_id}`}>{accounts.find((m) => m.id === e.merchant_id)?.dba_name ?? e.mid}</TextLink> : <span className="font-mono">{e.mid ?? "—"}</span>}
                        {e.kind === "layout_change" && <div className="max-w-md whitespace-normal text-xs text-slate-500">Found: {(e.details.headers as string[] | undefined)?.join(", ")}<br />Expected: {(e.details.expected as string[] | undefined)?.join(", ")}</div>}
                          {typeof e.details.reason === "string" && <div className="max-w-md whitespace-normal text-xs text-slate-500">{e.details.reason}</div>}</td>
                      <td className={table.tdRight}>{money(e.amount)}</td>
                      <td className={table.td + " min-w-80 whitespace-normal"}>
                        {sp.closed ? <><Badge tone={e.status === "resolved" ? "green" : "gray"}>{e.resolution}</Badge> <span className="text-xs text-slate-500">{e.note} · {dateTime(e.resolved_at)}</span></>
                          : !s.isOwner ? <span className="text-xs text-slate-500">Waiting for the owner</span>
                          : e.kind === "ambiguous_change" ? (
                            <ActionForm action={decideAmbiguous.bind(null, e.id)}>
                              <select name="decision" aria-label="Decision" className={input} defaultValue="replace">
                                <option value="replace">Replace an existing line with this amount</option><option value="add">Add as a new line</option><option value="reject">Reject this row</option>
                              </select>
                              <select name="line_id" aria-label="Residual line" className={input}>
                                <option value="">Line it replaces (for replace)…</option>
                                {((e.details.candidates as string[] | undefined) ?? []).map((c) => <option key={c} value={c}>{c.slice(0, 8)}</option>)}
                              </select>
                              <input name="note" required minLength={3} placeholder="Reason" className={input} />
                            </ActionForm>
                          ) : e.kind === "layout_change" ? (
                            <ActionForm action={approveLayoutFromException.bind(null, e.processor_id, (e.details.headers as string[]) ?? [], (e.details.program_id as string | undefined) ?? null, e.details.source === "api" ? "api" : "file")} submit="Approve new layout">
                              <input name="note" required minLength={3} placeholder="Why the new columns are right" className={input} />
                            </ActionForm>
                          ) : (
                            <ActionForm action={resolveException.bind(null, e.id)}>
                              <select name="action" aria-label="What to do" className={input}>{(actionsFor[e.kind] ?? []).map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select>
                              {["unknown_account", "ambiguous_account"].includes(e.kind) && (
                                <select name="merchant_id" aria-label="Account" className={input} defaultValue=""><option value="">Account (for link)…</option>{accounts.map((m) => <option key={m.id} value={m.id}>{m.mid} — {m.dba_name}</option>)}</select>
                              )}
                              <input name="note" required minLength={3} placeholder="Reason (kept in the audit log)" className={input} />
                            </ActionForm>
                          )}
                      </td>
                    </tr>))}
                  </tbody>
                </table>
              )}
              {list.length === 0 && b && b.unpublished_lines > 0 && <div className="p-5"><Alert tone="blue">No open exceptions. {b.unpublished_lines} line(s) are ready to publish.</Alert></div>}
            </Card>
          );
        })}
      </div>
    </>
  );
}
