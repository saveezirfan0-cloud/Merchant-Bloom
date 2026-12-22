import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Card, PageHeader, TextLink } from "@/components/ui";
import { MerchantForm } from "../../MerchantForm";
import { deleteMerchant, updateMerchant } from "../../actions";
import { DeleteMerchantForm } from "./DeleteMerchantForm";
import type { IsoPartner, Merchant } from "@/lib/types";

export const metadata: Metadata = { title: "Edit merchant" };

export default async function EditMerchant({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data: merchant }, { data: partners }, { data: note }, { count: lineCount }, { data: procs }, { data: people }] = await Promise.all([
    supabase.from("merchants").select("*").eq("id", id).maybeSingle<Merchant>(),
    supabase.from("iso_partners").select("*").order("name"),
    supabase.from("merchant_notes").select("notes").eq("merchant_id", id).maybeSingle<{ notes: string }>(),
    supabase.from("residual_lines").select("id", { count: "exact", head: true }).eq("merchant_id", id),
    supabase.from("processors").select("id, name").order("name"),
    supabase.from("profiles").select("id, full_name, email").in("role", ["owner", "staff"]).eq("active", true).order("full_name"),
  ]);
  if (!merchant) notFound();
  return (
    <>
      <PageHeader eyebrow={<TextLink href={`/merchants/${id}`}>← {merchant.dba_name}</TextLink>} title="Edit merchant" />
      <Card>
        <MerchantForm action={updateMerchant.bind(null, id)} merchant={merchant} partners={(partners ?? []) as IsoPartner[]} cancelHref={`/merchants/${id}`}
          notes={note?.notes ?? ""} canAssign={s.isOwner}
          processors={procs ?? []} people={(people ?? []).map((p) => ({ id: p.id, name: p.full_name ?? p.email }))}
          canHouseApprove={s.isOwner} canRestrict={s.isPrivateOwner} />
      </Card>
      {s.isOwner && (lineCount ?? 0) === 0 && (
        <Card title="Delete merchant" className="mt-6"><DeleteMerchantForm action={deleteMerchant.bind(null, id)} /></Card>
      )}
    </>
  );
}
