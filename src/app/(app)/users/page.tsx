import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, PageHeader, TextLink, table } from "@/components/ui";
import { dateOnly } from "@/lib/format";
import { env } from "@/lib/env";
import type { IsoPartner, Profile } from "@/lib/types";
import { AccessForm, NewUserForm } from "./UserForms";
import { ActionForm } from "@/components/ActionForm";
import { Field, Select } from "@/components/fields";
import { accountOptions } from "@/lib/people";
import { GrantGrid } from "./GrantGrid";
import { STANDARD } from "@/lib/lists";
import { createUser, invite, offboard, updateAccess } from "./actions";

export const metadata: Metadata = { title: "Users & access" };

export default async function UsersPage() {
  const s = await requireRole("owner");
  const supabase = await createClient();
  const [{ data: uRaw }, { data: pRaw }, { data: rRaw }] = await Promise.all([
    supabase.from("profiles").select("*").order("created_at"),
    supabase.from("iso_partners").select("*").order("name"),
    supabase.from("referral_partners").select("id, name").order("name"),
  ]);
  const referrals = (rRaw ?? []) as { id: string; name: string }[];
  const merchants = (await accountOptions()).map(([id, name]) => ({ id, name }));
  const users = (uRaw ?? []) as Profile[];
  const partners = (pRaw ?? []) as IsoPartner[];

  return (
    <>
      <PageHeader title="Users & access" description="Owners manage logins. Staff can edit merchants, import files and record corrections. ISO partner logins are read-only and see only their partner's merchants. Referral partner logins see only their own referrals and statement." />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card className="lg:col-span-2" padded={false}>
          <div className={table.wrap}>
            <table className={table.table + " w-full"}>
              <thead><tr><th className={table.th}>User</th><th className={table.thRight}>Role · partner · status</th></tr></thead>
              <tbody>
                {users.map((u) => (
                  <tr key={u.id} className={table.row}>
                    <td className={table.td}>
                      <div className="font-medium text-slate-900"><TextLink href={`/users/${u.id}`}>{u.full_name ?? u.email}</TextLink> {u.id === s.userId && <Badge tone="green">you</Badge>}</div>
                      <div className="text-xs text-slate-500">{u.email} · since {dateOnly(u.created_at)}</div>
                      {!u.role && <Badge tone="amber" className="mt-1">No access</Badge>}
                      {!u.active && <Badge tone="red" className="mt-1">Disabled</Badge>}
                    </td>
                    <td className={table.td}><AccessForm action={updateAccess.bind(null, u.id)} user={u} partners={partners} referrals={referrals} merchants={merchants} isSelf={u.id === s.userId} /></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </Card>
        <div className="space-y-6"><Card title="Invite someone" description="They set their own password through a one-time link. You pass the link on; the CRM sends nothing."><ActionForm action={invite} submit="Create the invitation" resetOnOk={false}>
            <Field label="Full name" name="full_name" required /><Field label="Email" name="email" type="email" required /><Field label="They are"><Select name="role" required empty="Choose…" options={[["staff", "Staff"], ["owner", "Admin (owner role)"], ["cpa", "Accountant (export only)"], ...partners.map((p) => [`iso:${p.id}`, `${p.name} (ISO)`] as const), ...referrals.map((r) => [`referral:${r.id}`, `${r.name} (referral)`] as const), ...merchants.map((m) => [`merchant:${m.id}`, `${m.name} (merchant)`] as const)]} /></Field>
            <details><summary className="cursor-pointer text-xs font-medium text-emerald-700">What staff may do</summary><GrantGrid held={STANDARD} /></details></ActionForm></Card>
          <Card title="Create a login with a temporary password"><NewUserForm action={createUser} partners={partners} referrals={referrals} merchants={merchants} enabled={env.hasServiceRoleKey()} /></Card>
          <Card title="Someone is leaving" description="Hands their open work to a colleague, removes program access and mailboxes, ends their sessions and blocks sign-in."><ActionForm action={offboard} submit="Remove access" variant="danger" confirm="Remove this person's access now?">
            <Field label="Person"><Select name="profile_id" required empty="Choose…" options={users.filter((u) => u.active && u.id !== s.userId).map((u) => [u.id, u.full_name ?? u.email] as const)} /></Field><Field label="Who takes over (owner and staff)"><Select name="backup" empty="Not needed" options={users.filter((u) => u.active && (u.role === "owner" || u.role === "staff")).map((u) => [u.id, u.full_name ?? u.email] as const)} /></Field><Field label="Reason" name="reason" required minLength={3} /></ActionForm></Card></div>
      </div>
    </>
  );
}
