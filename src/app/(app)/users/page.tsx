import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, PageHeader, table } from "@/components/ui";
import { dateOnly } from "@/lib/format";
import { env } from "@/lib/env";
import type { IsoPartner, Profile } from "@/lib/types";
import { AccessForm, NewUserForm } from "./UserForms";
import { createUser, updateAccess } from "./actions";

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
                      <div className="font-medium text-slate-900">{u.full_name ?? "—"} {u.id === s.userId && <Badge tone="green">you</Badge>}</div>
                      <div className="text-xs text-slate-500">{u.email} · since {dateOnly(u.created_at)}</div>
                      {!u.role && <Badge tone="amber" className="mt-1">No access</Badge>}
                      {!u.active && <Badge tone="red" className="mt-1">Disabled</Badge>}
                    </td>
                    <td className={table.td}><AccessForm action={updateAccess.bind(null, u.id)} user={u} partners={partners} referrals={referrals} isSelf={u.id === s.userId} /></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </Card>
        <Card title="Create a login"><NewUserForm action={createUser} partners={partners} referrals={referrals} enabled={env.hasServiceRoleKey()} /></Card>
      </div>
    </>
  );
}
