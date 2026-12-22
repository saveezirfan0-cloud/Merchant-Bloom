import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Badge, Card, EmptyState, PageHeader, TextLink, cx, input, label, table } from "@/components/ui";
import { dateOnly, dateTime } from "@/lib/format";
import { PriorityBadge, TaskFields } from "./TaskFields";
import { createTask, setTaskStatus } from "./actions";

export const metadata: Metadata = { title: "Tasks" };

export default async function TasksPage({ searchParams }: { searchParams: Promise<{ all?: string; person?: string; show?: string }> }) {
  const s = await requireRole("owner", "staff");
  const sp = await searchParams;
  const supabase = await createClient();
  let q = supabase.from("tasks").select("id, title, details, assigned_to, backup_to, due_on, status, recurrence, lead_id, merchant_id, sanitized, neutral_ref, protected, work_state, due_at, priority")
    .order("status").order("due_on", { ascending: true, nullsFirst: false }).limit(500);
  // The numbers on the team page open these lists; both use the same rule for "overdue".
  if (s.isOwner && sp.person) q = sp.person === "none" ? q.is("assigned_to", null) : q.eq("assigned_to", sp.person);
  else if (!sp.all) q = q.or(`assigned_to.eq.${s.userId},backup_to.eq.${s.userId}`);
  if (sp.show === "overdue") q = q.eq("task_overdue", true);
  else if (sp.show === "open") q = q.eq("status", "open");
  else if (sp.show === "done") q = q.eq("status", "done").gt("completed_at", new Date(new Date().getTime() - 30 * 86_400_000).toISOString());
  const [{ data }, { data: staff }, { data: programs }] = await Promise.all([
    q,
    supabase.from("profiles").select("id, full_name, email").in("role", ["owner", "staff"]).eq("active", true),
    s.isPrivateOwner ? supabase.from("programs").select("id, name, neutral_ref, processors!inner(visibility, name)").eq("processors.visibility", "selective") : Promise.resolve({ data: [] }),
  ]);
  const people = (staff ?? []) as { id: string; full_name: string | null; email: string }[];
  const person = (id: string | null) => people.find((p) => p.id === id)?.full_name ?? "—";
  const today = new Date().toISOString().slice(0, 10);
  type Task = { id: string; priority: string; title: string; details: string | null; assigned_to: string | null; backup_to: string | null; due_on: string | null; recurrence: string; status: string; lead_id: string | null; merchant_id: string | null; sanitized: boolean; neutral_ref: string | null; protected: boolean; work_state: string | null; due_at: string | null };

  return (
    <>
      <PageHeader title="Tasks" description="Your follow-ups with deadlines. Work released from a selective provider shows only a neutral reference."
        actions={<>{s.isOwner && <TextLink href="/tasks/team">Team workload</TextLink>}<TextLink href={sp.all || sp.person ? "/tasks" : "/tasks?all=1"}>{sp.all || sp.person ? "Only mine" : "Everyone's tasks"}</TextLink></>} />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className="lg:col-span-2">
          {!data?.length ? <EmptyState title="Nothing to do" /> : (
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>Task</th><th className={table.th}>Owner</th><th className={table.th}>Due</th><th className={table.th}><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{(data as Task[]).map((t) => (
                <tr key={t.id} className={table.row}>
                  <td className={table.td + " whitespace-normal"}>
                    <TextLink href={`/tasks/${t.id}`} className={cx(t.status !== "open" && "!text-slate-500 line-through")}>{t.title}</TextLink>
                    <div className="text-xs text-slate-500">
                      {t.sanitized ? <Badge tone="violet">{t.neutral_ref}</Badge> : null}
                      {t.protected && <Badge tone="blue">assignment, {(t.work_state ?? "assigned").replace("_", " ")}</Badge>}
                      <PriorityBadge value={t.priority} />
                      {t.recurrence !== "none" && <Badge>{t.recurrence}</Badge>}
                      {t.lead_id && <TextLink href={`/leads/${t.lead_id}`}>Lead</TextLink>}
                      {t.merchant_id && <TextLink href={`/merchants/${t.merchant_id}`}>Account</TextLink>}
                    </div>
                  </td>
                  <td className={table.td}>{person(t.assigned_to)}{t.backup_to && <div className="text-xs text-slate-500">backup {person(t.backup_to)}</div>}</td>
                  <td className={cx(table.td, t.status === "open" && t.due_on && t.due_on < today && "text-rose-600")}>{t.due_at ? dateTime(t.due_at) : dateOnly(t.due_on)}</td>
                  <td className={table.td}>{t.status === "open" && t.protected ? <TextLink href={`/tasks/${t.id}`}>Open</TextLink> : t.status === "open"
                    ? <ActionForm action={setTaskStatus.bind(null, t.id, "done")} submit="Done" variant="secondary" />
                    : <Badge tone={t.status === "done" ? "green" : "gray"}>{t.status}</Badge>}</td>
                </tr>))}
              </tbody>
            </table>
          )}
        </Card>
        <Card title="New task">
          <ActionForm action={createTask} submit="Add task">
            <div><label className="block"><span className={label}>Task</span><input name="title" required className={input} /></label></div>
            <div><label className="block"><span className={label}>Details</span><textarea name="details" rows={2} className={input} /></label></div>
            <div><label className="block"><span className={label}>Assignee</span><select name="assigned_to" defaultValue={s.userId} className={input}>{people.map((p) => <option key={p.id} value={p.id}>{p.full_name ?? p.email}</option>)}</select></label></div>
            <div><label className="block"><span className={label}>Backup</span><select name="backup_to" className={input}><option value="">—</option>{people.map((p) => <option key={p.id} value={p.id}>{p.full_name ?? p.email}</option>)}</select></label></div>
            <div><label className="block"><span className={label}>Due</span><input type="date" name="due_on" className={input} /></label></div>
            <div><label className="block"><span className={label}>Exact deadline (Eastern, optional)</span><input type="datetime-local" name="due_at" aria-label="Exact deadline" className={input} /></label>{s.isOwner && <p className="mt-1 text-xs text-slate-500">Work you give to someone else becomes an assignment: they hand it in, you accept it, and only you can move the deadline.</p>}</div>
            <TaskFields />
            {s.isPrivateOwner && (programs ?? []).length > 0 && (
              <fieldset className="rounded-lg border border-violet-200 p-3">
                <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="sanitized" /> Sanitized release (selective provider)</label>
                <select name="program_id" aria-label="Program" className={input + " mt-2"}><option value="">Program…</option>{(programs as { id: string; name: string; neutral_ref: string }[]).map((p) => <option key={p.id} value={p.id}>{p.neutral_ref} — {p.name}</option>)}</select>
                <p className="mt-1 text-xs text-slate-500">The assignee sees the title and a neutral reference only, and only while you have granted them access. Write the title without the provider&apos;s name.</p>
              </fieldset>
            )}
          </ActionForm>
        </Card>
      </div>
    </>
  );
}
