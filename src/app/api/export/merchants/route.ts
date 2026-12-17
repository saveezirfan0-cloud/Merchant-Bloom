import { toCsv } from "@/lib/csv";
import { csvResponse, exportContext } from "@/lib/export";
import { logEvent } from "@/lib/audit";
import type { IsoPartner, Merchant } from "@/lib/types";

export const dynamic = "force-dynamic";

export async function GET() {
  const ctx = await exportContext();
  if ("error" in ctx) return ctx.error;
  const { supabase } = ctx;
  const [{ data: m, error }, { data: p }] = await Promise.all([
    supabase.from("merchants").select("*").order("dba_name").limit(50000),
    supabase.from("iso_partners").select("*"),
  ]);
  if (error) return Response.json({ error: error.message }, { status: 500 });
  const partners = new Map(((p ?? []) as IsoPartner[]).map((x) => [x.id, x]));
  const rows = (m ?? []) as Merchant[];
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
