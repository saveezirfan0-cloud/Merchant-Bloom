import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Card, PageHeader, TextLink } from "@/components/ui";
import { MerchantForm } from "../../MerchantForm";
import { updateMerchant } from "../../actions";
import type { IsoPartner, Merchant } from "@/lib/types";

export const metadata: Metadata = { title: "Edit merchant" };

export default async function EditMerchant({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const s = await requireRole("owner", "staff");
  const supabase = await createClient();
  const [{ data: merchant }, { data: partners }, { data: note }] = await Promise.all([
    supabase.from("merchants").select("*").eq("id", id).maybeSingle<Merchant>(),
    supabase.from("iso_partners").select("*").order("name"),
    supabase.from("merchant_notes").select("notes").eq("merchant_id", id).maybeSingle<{ notes: string }>(),
  ]);
  if (!merchant) notFound();
  return (
    <>
      <PageHeader eyebrow={<TextLink href={`/merchants/${id}`}>← {merchant.dba_name}</TextLink>} title="Edit merchant" />
      <Card>
        <MerchantForm action={updateMerchant.bind(null, id)} merchant={merchant} partners={(partners ?? []) as IsoPartner[]} cancelHref={`/merchants/${id}`}
          notes={note?.notes ?? ""} canAssign={s.isOwner} />
      </Card>
    </>
  );
}
