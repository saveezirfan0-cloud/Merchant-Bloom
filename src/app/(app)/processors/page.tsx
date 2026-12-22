import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Alert, Badge, Card, EmptyState, PageHeader, input, label, table } from "@/components/ui";
import { dateTime } from "@/lib/format";
import { createProcessor, createProgram, grantProgram, revokeProgram, setProgramFlag, updateProcessor } from "./actions";

export const metadata: Metadata = { title: "Processors & programs" };

type Processor = { id: string; name: string; visibility: "open" | "selective" | "locked"; created_at: string };
type Program = { id: string; processor_id: string; name: string; category: string; owner_only: boolean; is_default: boolean; neutral_ref: string; fixed_payout: boolean; needs_terms: boolean };
type Grant = { id: number; program_id: string; profile_id: string; granted_at: string; revoked_at: string | null };
type History = { id: number; processor_id: string; old_name: string; new_name: string; changed_at: string };

const visTone = { open: "green", selective: "amber", locked: "red" } as const;
const visText = {
  open: "Open — staff can work on it",
  selective: "Selective — hidden; you can release sanitized tasks to named staff",
  locked: "Locked — owner only, overrides every grant",
};

export default async function ProcessorsPage() {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data: procs }, { data: progs }, { data: grants }, { data: hist }, { data: staff }] = await Promise.all([
    supabase.from("processors").select("id, name, visibility, created_at").order("name"),
    supabase.from("programs").select("id, processor_id, name, category, owner_only, is_default, neutral_ref, fixed_payout, needs_terms").order("name"),
    supabase.from("program_grants").select("id, program_id, profile_id, granted_at, revoked_at").is("revoked_at", null),
    supabase.from("processor_name_history").select("id, processor_id, old_name, new_name, changed_at").order("changed_at", { ascending: false }),
    s.isOwner ? supabase.from("profiles").select("id, full_name, email").eq("role", "staff").eq("active", true) : Promise.resolve({ data: [] }),
  ]);
  const processors = (procs ?? []) as Processor[];
  const programs = (progs ?? []) as Program[];
  const staffList = (staff ?? []) as { id: string; full_name: string | null; email: string }[];
  const who = (id: string) => staffList.find((x) => x.id === id)?.full_name ?? staffList.find((x) => x.id === id)?.email ?? id.slice(0, 8);

  return (
    <>
      <PageHeader title="Processors & programs"
        description="Every processor and program has a permanent ID, so you can rename them yourself without breaking history. A MID is stored as text and is unique within its program." />
      {s.isOwner && !s.isPrivateOwner && (
        <div className="mb-6"><Alert tone="amber" title="Private providers are hidden">Only the designated owner, signed in with two-factor, sees selective and locked providers. Anyone else gets the same answer as for a record that does not exist.</Alert></div>
      )}
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          {processors.length === 0 && <Card><EmptyState title="No processors yet">The owner adds processors here, then imports account and residual files for them.</EmptyState></Card>}
          {processors.map((p) => {
            const mine = programs.filter((g) => g.processor_id === p.id);
            const h = (hist ?? []).filter((x: History) => x.processor_id === p.id) as History[];
            return (
              <Card key={p.id} title={<span className="flex items-center gap-2">{p.name}<Badge tone={visTone[p.visibility]}>{p.visibility}</Badge></span>}
                description={<span className="font-mono">{p.id}</span>}>
                {s.isPrivateOwner && (
                  <ActionForm action={updateProcessor.bind(null, p.id)} inline submit="Save" resetOnOk={false}>
                    <div className="min-w-48 flex-1"><label className="block"><span className={label}>Name</span><input name="name" defaultValue={p.name} className={input} /></label></div>
                    <div><label className="block"><span className={label}>Visibility</span>
                      <select name="visibility" defaultValue={p.visibility} className={input}>
                        {(["open", "selective", "locked"] as const).map((v) => <option key={v} value={v}>{v}</option>)}
                      </select></label></div>
                  </ActionForm>
                )}
                <p className="mt-2 text-xs text-slate-500">{visText[p.visibility]}</p>
                <div className="relative mt-4 overflow-x-auto">
                  <table className={table.table + " w-full"}>
                    <thead><tr><th className={table.th}>Program</th><th className={table.th}>Category</th><th className={table.th}>Neutral ref</th><th className={table.th}>Access</th></tr></thead>
                    <tbody>
                      {mine.map((g) => {
                        const gs = ((grants ?? []) as Grant[]).filter((x) => x.program_id === g.id);
                        return (
                          <tr key={g.id} className={table.row}>
                            <td className={table.td}>{g.name}{g.is_default && <span className="ml-1 text-xs text-slate-500">(default)</span>}
                              {g.fixed_payout && <span className="ml-1"><Badge tone="amber">fixed payout</Badge></span>}
                              {g.needs_terms && <span className="ml-1"><Badge tone="amber">terms per account</Badge></span>}
                              {s.isPrivateOwner && <><ActionForm action={setProgramFlag.bind(null, g.id, "fixed_payout", !g.fixed_payout)} inline submit={g.fixed_payout ? "Use percentage payout" : "Pays a fixed amount per item"} variant="ghost"><span /></ActionForm>
                                <ActionForm action={setProgramFlag.bind(null, g.id, "needs_terms", !g.needs_terms)} inline submit={g.needs_terms ? "Allow the partner's default terms" : "Require terms per account"} variant="ghost"><span /></ActionForm></>}</td>
                            <td className={table.td}>{g.category}</td>
                            <td className={table.td + " font-mono text-xs"}>{g.neutral_ref}</td>
                            <td className={table.td}>
                              {p.visibility === "open" ? <span className="text-xs text-slate-500">All staff</span> : (
                                <div className="space-y-1">
                                  {gs.map((x) => (
                                    <ActionForm key={x.id} action={revokeProgram.bind(null, g.id, x.profile_id)} inline submit="Revoke" variant="ghost">
                                      <span className="text-xs">{who(x.profile_id)} · since {dateTime(x.granted_at)}</span>
                                    </ActionForm>
                                  ))}
                                  {p.visibility === "selective" && s.isPrivateOwner && staffList.length > 0 && (
                                    <ActionForm action={grantProgram.bind(null, g.id)} inline submit="Release tasks" variant="secondary">
                                      <select name="profile_id" aria-label="Person" className={input + " w-48"} defaultValue="">
                                        <option value="" disabled>Staff member…</option>
                                        {staffList.map((x) => <option key={x.id} value={x.id}>{x.full_name ?? x.email}</option>)}
                                      </select>
                                    </ActionForm>
                                  )}
                                  {p.visibility === "locked" && <span className="text-xs text-slate-500">Owner only</span>}
                                </div>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
                {s.isPrivateOwner && (
                  <details className="mt-3"><summary className="cursor-pointer text-sm font-medium text-emerald-700">Add a program</summary>
                    <ActionForm action={createProgram.bind(null, p.id)} inline submit="Add program" className="mt-3">
                      <div><label className="block"><span className={label}>Name</span><input name="name" required className={input} /></label></div>
                      <div><label className="block"><span className={label}>Category</span><input name="category" placeholder="standard, low risk, ACH…" className={input} /></label></div>
                      <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="owner_only" /> Owner only</label>
                    </ActionForm>
                  </details>
                )}
                {h.length > 0 && (
                  <div className="mt-3 text-xs text-slate-500">Renamed: {h.map((x) => `${x.old_name} → ${x.new_name} (${dateTime(x.changed_at)})`).join("; ")}</div>
                )}
              </Card>
            );
          })}
        </div>
        {s.isPrivateOwner && (
          <Card title="Add processor" description="New processors start locked until you open them to staff.">
            <ActionForm action={createProcessor} submit="Add processor">
              <div><label className="block"><span className={label}>Name</span><input name="name" required className={input} /></label></div>
              <div><label className="block"><span className={label}>Visibility</span>
                <select name="visibility" defaultValue="locked" className={input}>
                  <option value="open">Open</option><option value="selective">Selective</option><option value="locked">Locked</option>
                </select></label></div>
            </ActionForm>
          </Card>
        )}
      </div>
    </>
  );
}
