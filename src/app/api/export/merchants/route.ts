import { toCsv } from "@/lib/csv";
import { csvResponse, exportContext } from "@/lib/export";
import { logEvent } from "@/lib/audit";
import { allRows } from "@/lib/pages";
import { accountsFor } from "@/lib/people";
import type { IsoPartner, Merchant } from "@/lib/types";

export const dynamic = "force-dynamic";

export async function GET() {
  const ctx = await exportContext(["owner", "iso"], "merchants");
  if ("error" in ctx) return ctx.error;
  const { supabase, profile } = ctx;
  const [{ data: rows, error }, { data: p }] = await Promise.all([
    allRows<Merchant>((a, b) => supabase.from(accountsFor(profile.role)).select("*").order("dba_name").order("id").range(a, b)),
    supabase.from("iso_partners").select("*"),
  ]);
  if (error) return Response.json({ error }, { status: 500 });
  const partners = new Map(((p ?? []) as IsoPartner[]).map((x) => [x.id, x]));
  const csv = toCsv(
    ["MID", "DBA Name", "Legal Name", "ISO Partner", "Processor", "Status", "Split Override %", "Partner Default Split %",
      "Contact", "Email", "Phone", "City", "State", "Opened On"],
    rows.map((r) => {
      const partner = r.iso_partner_id ? partners.get(r.iso_partner_id) : undefined;
      return [r.mid, r.dba_name, r.legal_name, partner?.name ?? "Unassigned", r.processor, r.status, r.split_pct_override,
        partner?.default_split_pct, r.contact_name, r.contact_email, r.contact_phone, r.city, r.state, r.opened_on];
    }),
  );
  await logEvent(supabase, "export", { kind: "merchants", rows: rows.length });
  return csvResponse(csv, `merchants_${new Date().toISOString().slice(0, 10)}.csv`);
}
