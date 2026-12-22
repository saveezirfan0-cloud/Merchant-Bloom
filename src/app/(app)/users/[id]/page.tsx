import type { Metadata } from "next";
import { refuse, requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Alert, Badge, Card, PageHeader, TextLink } from "@/components/ui";
import { dateTime, roleLabel, words } from "@/lib/format";
import { team } from "@/lib/people";
import type { Profile } from "@/lib/types";
import { GrantGrid } from "../GrantGrid";
import { addDepartment, endSessions, reassignWork, resetLink, revokeLink, saveGrants, saveStaffRecord } from "../actions";

export const metadata: Metadata = { title: "Person" };

export default async function Person({ params }: { params: Promise<{ id: string }> }) {
  const s = await requireRole("owner");
  const { id } = await params, sb = await createClient(), { data: u } = await sb.from("profiles").select("*").eq("id", id).maybeSingle<Profile>();
  if (!u) return refuse();
  const [{ data: rec }, { data: deps }, { data: grants }, { data: links }, { data: trail }, people] = await Promise.all([sb.from("staff_records").select("*").eq("profile_id", id).maybeSingle(), sb.from("departments").select("id, name").is("archived_at", null).order("name"),
    sb.from("module_grants").select("*").eq("profile_id", id).order("id", { ascending: false }).limit(200), sb.from("invitations").select("id, kind, email, expires_at, used_at, revoked_at, created_by, created_at").eq("profile_id", id).order("created_at", { ascending: false }).limit(10),
    sb.from("audit_log").select("id, created_at, action, new_data").eq("actor_id", id).in("action", ["sign_in", "sign_out", "export", "access_denied", "password_changed", "mfa_enrolled", "mfa_removed"]).order("id", { ascending: false }).limit(15), team()]);
  const now = new Date(), live = (grants ?? []).filter((g) => !g.revoked_at && (!g.expires_at || new Date(g.expires_at) > now)), self = id === s.userId, isTeam = u.role === "staff" || u.role === "owner";
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/users">← Users</TextLink>} title={u.full_name ?? u.email} description={<>{u.email} <Badge>{u.role ? roleLabel[u.role] : "no role"}</Badge> <Badge tone={u.active ? "green" : "red"}>{u.active ? "active" : "stopped"}</Badge>{u.is_designated_owner && <> <Badge tone="violet">designated owner</Badge></>}</>} />
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          {u.role === "staff" ? <Card title="What this person may do" description="Nothing is allowed unless it is ticked. Private providers stay with the designated owner whatever is ticked here.">
            <ActionForm action={saveGrants.bind(null, id)} submit="Save permissions" resetOnOk={false}><GrantGrid held={live.map((g) => `${g.module}:${g.action}`)} /><div className="grid gap-2 sm:grid-cols-2"><Field label="Reason" name="reason" required minLength={3} /><Field label="Only until (optional)" type="date" name="expires" /></div></ActionForm></Card>
            : <Alert tone="blue">{u.role === "owner" ? "Admins have every module. Private providers need the designated owner signed in with two steps." : "This login sees only its own records. Module permissions apply to staff."}</Alert>}
          {!!grants?.length && <Card title="Permission history" padded={false}><DataTable head={["Permission", "Given", "Ended"]} rows={grants.slice(0, 40).map((g) => [`${words(g.module)}: ${g.action}`, <div key="g">{dateTime(g.granted_at)}<Muted>{g.reason}, {people.name(g.granted_by)}</Muted></div>, g.revoked_at ? <div key="r">{dateTime(g.revoked_at)}<Muted>{people.name(g.revoked_by)}</Muted></div> : g.expires_at ? `ends ${dateTime(g.expires_at)}` : "in force"])} /></Card>}
          <Card title="Sign-ins and refused attempts" padded={false}><DataTable head={["When", "What", "Detail"]} empty="Nothing recorded" rows={(trail ?? []).map((a) => [dateTime(a.created_at), <Badge key="b" tone={a.action === "access_denied" ? "red" : "gray"}>{words(a.action)}</Badge>, <span key="d" className="text-xs">{[(a.new_data as Record<string, string> | null)?.path, (a.new_data as Record<string, string> | null)?.reason, (a.new_data as Record<string, string> | null)?.kind].filter(Boolean).join(" · ")}</span>])} /></Card>
        </div>
        <div className="space-y-6">
          {isTeam && <Card title="Department and manager"><ActionForm action={saveStaffRecord.bind(null, id)} resetOnOk={false}><Field label="Department"><Select name="department_id" empty="None" options={(deps ?? []).map((d) => [d.id, d.name] as const)} defaultValue={rec?.department_id} /></Field><Field label="Title" name="job_title" defaultValue={rec?.job_title ?? ""} /><Field label="Manager"><Select name="manager_id" empty="None" options={people.options.filter((o) => o[0] !== id)} defaultValue={rec?.manager_id} /></Field></ActionForm>
            <details className="mt-3"><summary className="cursor-pointer text-xs font-medium text-emerald-700">Add a department</summary><ActionForm action={addDepartment} submit="Add" variant="secondary" className="mt-2"><Field label="Name" name="name" required minLength={2} /></ActionForm></details></Card>}
          <Card title="Sign-in" description="Links work once. You pass them on; the CRM sends nothing.">
            {u.active && <ActionForm action={resetLink.bind(null, id)} submit="Make a password reset link" variant="secondary" resetOnOk={false} />}
            <ul className="mt-3 space-y-2 text-xs">{(links ?? []).map((l) => { const st = l.used_at ? "used" : l.revoked_at ? "cancelled" : new Date(l.expires_at) < now ? "ran out" : "waiting"; return <li key={l.id} className="flex items-center justify-between gap-2"><span>{l.kind === "invite" ? "Invitation" : "Reset"}, {dateTime(l.created_at)} <Badge tone={st === "waiting" ? "amber" : st === "used" ? "green" : "gray"}>{st}</Badge></span>{st === "waiting" && <ActionForm action={revokeLink.bind(null, l.id, id)} submit="Cancel" variant="ghost" />}</li>; })}</ul>
            {!self && u.active && <ActionForm action={endSessions.bind(null, id)} submit="Sign out everywhere" variant="danger" className="mt-4 border-t border-slate-100 pt-4"><Field label="Reason" name="reason" required minLength={3} /></ActionForm>}
          </Card>
          {isTeam && !self && <Card title="Hand over open work" description="Moves tasks, cases and leads. Deadlines stay."><ActionForm action={reassignWork.bind(null, id)} submit="Hand over" variant="secondary"><Field label="To"><Select name="to" required empty="Choose…" options={people.options.filter((o) => o[0] !== id)} /></Field><Field label="Reason" name="reason" required minLength={3} /></ActionForm></Card>}
        </div>
      </div>
    </>
  );
}
