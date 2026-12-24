import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Badge, Card, EmptyState, PageHeader, TextLink, button, cx, input, label, table } from "@/components/ui";
import { PIPELINE, stageTone } from "@/lib/leads";
import { dateOnly, stageLabel } from "@/lib/format";
import { acceptPartnerLead, createLead } from "./actions";

export const metadata: Metadata = { title: "Leads" };


type Lead = { id: string; dba_name: string; owner_name: string | null; contact_name: string | null; stage: string; stage_changed_at: string;
  next_action: string | null; next_action_due: string | null; assigned_to: string | null; source: string | null; review_status: string };

export default async function LeadsPage({ searchParams }: { searchParams: Promise<{ stage?: string; q?: string; new?: string }> }) {
  await requireRole("owner", "staff");
  const sp = await searchParams;
  const supabase = await createClient();
  let q = supabase.from("leads").select("id, dba_name, owner_name, contact_name, stage, stage_changed_at, next_action, next_action_due, assigned_to, source, review_status")
    .order("stage_changed_at", { ascending: false }).limit(500);
  if (sp.stage) q = q.eq("stage", sp.stage);
  const term = (sp.q ?? "").trim().replace(/[%,()]/g, " ").slice(0, 80);
  if (term) q = q.or(`dba_name.ilike.%${term}%,owner_name.ilike.%${term}%,contact_name.ilike.%${term}%`);
  const [{ data }, { data: counts }, { data: procs }, { data: partners }, { data: staff }] = await Promise.all([
    q,
    supabase.from("leads").select("stage"),
    supabase.from("processors").select("id, name").order("name"),
    supabase.from("iso_partners").select("id, name").order("name"),
    supabase.from("profiles").select("id, full_name, email").in("role", ["owner", "staff"]).eq("active", true),
  ]);
  const leads = (data ?? []) as Lead[];
  const n = (st: string) => (counts ?? []).filter((c) => c.stage === st).length;
  const people = (staff ?? []) as { id: string; full_name: string | null; email: string }[];
  const person = (id: string | null) => people.find((p) => p.id === id)?.full_name ?? "—";

  return (
    <>
      <PageHeader title="Leads" description="From first contact to the first matched residual. Every move is dated and records who made it; holds, declines, withdrawals and closures need a reason."
        actions={<Link href="/leads?new=1" className={button("primary")}>New lead</Link>} />
      <div className="mb-4 flex flex-wrap gap-1.5">
        <Link href="/leads" className={cx("rounded-full px-3 py-1 text-xs font-medium ring-1 ring-inset", !sp.stage ? "bg-slate-900 text-white ring-slate-900" : "bg-white text-slate-600 ring-slate-200")}>All ({counts?.length ?? 0})</Link>
        {[...PIPELINE, "on_hold", "declined", "withdrawn", "closed"].map((st) => (
          <Link key={st} href={`/leads?stage=${st}`} className={cx("rounded-full px-3 py-1 text-xs font-medium ring-1 ring-inset", sp.stage === st ? "bg-slate-900 text-white ring-slate-900" : "bg-white text-slate-600 ring-slate-200")}>
            {stageLabel[st]} ({n(st)})
          </Link>
        ))}
      </div>
      {sp.new && (
        <Card title="New lead" className="mb-6">
          <ActionForm action={createLead} submit="Create lead" className="grid gap-3 sm:grid-cols-3">
            <div><label className="block"><span className={label}>DBA name *</span><input name="dba_name" required className={input} /></label></div>
            <div><label className="block"><span className={label}>Legal name</span><input name="legal_name" className={input} /></label></div>
            <div><label className="block"><span className={label}>Owner</span><input name="owner_name" className={input} /></label></div>
            <div><label className="block"><span className={label}>Contact</span><input name="contact_name" className={input} /></label></div>
            <div><label className="block"><span className={label}>Email</span><input name="contact_email" type="email" className={input} /></label></div>
            <div><label className="block"><span className={label}>Phone</span><input name="contact_phone" className={input} /></label></div>
            <div><label className="block"><span className={label}>Source</span><input name="source" placeholder="Referral, website, event…" className={input} /></label></div>
            <div><label className="block"><span className={label}>Processor</span><select name="processor_id" className={input}><option value="">—</option>{(procs ?? []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label></div>
            <div><label className="block"><span className={label}>ISO partner</span><select name="iso_partner_id" className={input}><option value="">House</option>{(partners ?? []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label></div>
            <div><label className="block"><span className={label}>Assigned to</span><select name="assigned_to" className={input}><option value="">—</option>{people.map((p) => <option key={p.id} value={p.id}>{p.full_name ?? p.email}</option>)}</select></label></div>
            <div><label className="block"><span className={label}>Next action</span><input name="next_action" className={input} /></label></div>
            <div><label className="block"><span className={label}>Due</span><input name="next_action_due" type="date" className={input} /></label></div>
          </ActionForm>
        </Card>
      )}
      <Card padded={false}>
        <form className="flex gap-2 border-b border-slate-100 p-3">
          {sp.stage && <input type="hidden" name="stage" value={sp.stage} />}
          <input name="q" defaultValue={sp.q} placeholder="Search DBA, owner or contact" className={input + " max-w-sm"} />
          <button className={button("secondary")}>Search</button>
        </form>
        {leads.length === 0 ? <EmptyState title="No leads here yet" /> : (
          <table className={table.table + " w-full"}>
            <thead><tr><th className={table.th}>Business</th><th className={table.th}>Stage</th><th className={table.th}>Next action</th><th className={table.th}>Assigned</th><th className={table.th}>Since</th></tr></thead>
            <tbody>{leads.map((l) => (
              <tr key={l.id} className={table.row}>
                <td className={table.td}><TextLink href={`/leads/${l.id}`}>{l.dba_name}</TextLink><div className="text-xs text-slate-500">{[l.owner_name, l.source].filter(Boolean).join(" · ") || "—"}</div></td>
                <td className={table.td}><Badge tone={stageTone(l.stage)}>{stageLabel[l.stage]}</Badge>{l.review_status === "waiting" && <div className="mt-1"><ActionForm action={acceptPartnerLead.bind(null, l.id)} submit="Accept partner lead" variant="secondary" /></div>}</td>
                <td className={table.td}>{l.next_action ?? "—"}{l.next_action_due && <div className={cx("text-xs", l.next_action_due < new Date().toISOString().slice(0, 10) ? "text-rose-600" : "text-slate-500")}>due {dateOnly(l.next_action_due)}</div>}</td>
                <td className={table.td}>{person(l.assigned_to)}</td>
                <td className={table.td}>{dateOnly(l.stage_changed_at)}</td>
              </tr>))}
            </tbody>
          </table>
        )}
      </Card>
    </>
  );
}
