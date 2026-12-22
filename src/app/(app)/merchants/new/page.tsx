import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Card, PageHeader, TextLink } from "@/components/ui";
import { MerchantForm } from "../MerchantForm";
import { createMerchant } from "../actions";
import type { IsoPartner } from "@/lib/types";

export const metadata: Metadata = { title: "New merchant" };

export default async function NewMerchant() {
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data }, { data: procs }, { data: people }] = await Promise.all([
    supabase.from("iso_partners").select("*").order("name"),
    supabase.from("processors").select("id, name").order("name"),
    supabase.from("profiles").select("id, full_name, email").in("role", ["owner", "staff"]).eq("active", true).order("full_name"),
  ]);
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/merchants">← Merchants</TextLink>} title="New merchant" />
      <Card><MerchantForm action={createMerchant} partners={(data ?? []) as IsoPartner[]} cancelHref="/merchants" canSetSplit={s.isOwner}
        processors={procs ?? []} people={(people ?? []).map((p) => ({ id: p.id, name: p.full_name ?? p.email }))}
        canHouseApprove={s.isOwner} canRestrict={s.isPrivateOwner} /></Card>
    </>
  );
}
