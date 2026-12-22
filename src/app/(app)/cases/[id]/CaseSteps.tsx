import { ActionForm } from "@/components/ActionForm";
import { Muted, Select } from "@/components/fields";
import { Badge, Card, input } from "@/components/ui";
import { dateOnly } from "@/lib/format";
import { team } from "@/lib/people";
import { createClient } from "@/lib/supabase/server";
import { today } from "@/lib/time";
import { caseStep } from "../actions";

type Check = { id: number; section: string | null; label: string; required: boolean; done: boolean; seq: number };
type Step = { id: number; seq: number; title: string; department: string | null; instructions: string | null; due_on: string | null; required: boolean; needs_attachment: boolean; status: string; assigned_to: string | null; note: string | null; case_checks: Check[]; case_task_files: { vault_documents: { id: string; ref: string } | null }[] };

export async function CaseSteps({ caseId, merchantId, closed, choice, isOwner }: { caseId: string; merchantId: string | null; closed: boolean; choice: string | null; isOwner: boolean }) {
  const sb = await createClient(), [{ data }, people, { data: docs }] = await Promise.all([sb.from("case_tasks").select("*, case_checks(*), case_task_files(vault_documents(id, ref))").eq("case_id", caseId).order("seq"), team(), merchantId ? sb.from("vault_documents").select("id, ref, kind").eq("merchant_id", merchantId).is("purged_at", null).order("created_at", { ascending: false }).limit(100) : Promise.resolve({ data: [] })]);
  const steps = (data ?? []) as unknown as Step[], done = steps.filter((x) => x.status !== "open").length;
  if (!steps.length) return choice ? <Card title="Steps"><p className="text-sm text-slate-600">{choice}</p></Card> : null;
  const blocked = await Promise.all(steps.map(async (x) => (x.status === "open" ? ((await sb.rpc("case_blockers", { p_task: x.id })).data as string[] | null) ?? [] : [])));
  return (
    <Card title={`Steps, ${done} of ${steps.length} finished`} description={choice ?? undefined}><ol className="space-y-4">{steps.map((x, i) => { const act = (a: string) => caseStep.bind(null, x.id, caseId, a), open = x.status === "open" && !closed; return (
      <li key={x.id} className="rounded-lg border border-slate-200 p-4 text-sm"><div className="flex flex-wrap items-center gap-2"><b>{x.seq}. {x.title}</b><Badge tone={x.status === "done" ? "green" : x.status === "exception" ? "violet" : x.due_on && x.due_on < today() ? "red" : "blue"}>{x.status === "open" ? `due ${dateOnly(x.due_on)}` : x.status}</Badge>{!x.required && <Badge>optional</Badge>}{x.department && <span className="text-xs text-slate-500">{x.department}</span>}<span className="text-xs text-slate-500">{people.name(x.assigned_to)}</span></div>
        {x.instructions && <p className="mt-1 text-slate-600">{x.instructions}</p>}{x.note && <Muted>{x.note}</Muted>}
        {!!x.case_checks.length && <ul className="mt-3 space-y-1">{[...x.case_checks].sort((a, b) => a.seq - b.seq).map((c) => <li key={c.id} className="flex items-center gap-2">{open ? <ActionForm action={act(c.done ? "uncheck" : "check")} submit={null} inline><input type="hidden" name="value" value={c.id} /><button aria-pressed={c.done} className="flex items-center gap-2 text-left"><span aria-hidden className={`grid size-4 place-items-center rounded border text-[10px] ${c.done ? "border-emerald-600 bg-emerald-600 text-white" : "border-slate-400"}`}>{c.done ? "✓" : ""}</span>{c.section ? `${c.section}: ` : ""}{c.label}{!c.required && <span className="text-xs text-slate-500">(optional)</span>}</button></ActionForm> : <span>{c.done ? "✓" : "–"} {c.label}</span>}</li>)}</ul>}
        {!!x.case_task_files.length && <Muted>Documents: {x.case_task_files.map((f) => f.vault_documents?.ref ?? "restricted").join(", ")}</Muted>}
        {open && <div className="mt-3 flex flex-wrap items-end gap-4">
          {x.needs_attachment && !!docs?.length && <ActionForm action={act("attach")} submit="Attach" variant="secondary" inline><Select name="value" ariaLabel="Document" required empty="Document…" options={docs.map((d) => [d.id, `${d.ref}, ${d.kind.replace("_", " ")}`] as const)} className="w-52" /></ActionForm>}
          <ActionForm action={act("assign")} submit="Assign" variant="ghost" inline><Select name="value" ariaLabel="Assign to" options={people.options} empty="Nobody yet" defaultValue={x.assigned_to} className="w-44" /></ActionForm>
          {blocked[i].length ? <p className="text-xs text-amber-700">Before it can finish: {blocked[i].join(". ")}</p> : <ActionForm action={act("done")} submit="Finish step" inline><input name="value" placeholder="Note (optional)" aria-label="Note" className={input + " w-48"} /></ActionForm>}
          {isOwner && !!blocked[i].length && <details><summary className="cursor-pointer text-xs font-medium text-slate-600">Allow an exception</summary><ActionForm action={act("exception")} submit="Allow" variant="danger" inline className="mt-2"><input name="value" required minLength={5} placeholder="Reason and evidence" aria-label="Reason and evidence" className={input + " w-64"} /></ActionForm></details>}</div>}
        {!open && !closed && isOwner && <ActionForm action={act("reopen")} submit="Reopen step" variant="ghost" className="mt-2" />}</li>); })}</ol></Card>
  );
}
