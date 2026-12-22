import { NextRequest } from "next/server";
import { toCsv } from "@/lib/csv";
import { toPeriod } from "@/lib/format";
import { csvResponse, exportContext } from "@/lib/export";
import { logEvent } from "@/lib/audit";
import { allRows } from "@/lib/pages";
import type { ResidualRow } from "@/lib/types";

export const dynamic = "force-dynamic";

export async function GET(req: NextRequest) {
  const ctx = await exportContext(["owner", "iso"], "residuals");
  if ("error" in ctx) return ctx.error;
  const { supabase, profile } = ctx;
  const staff = profile.role === "owner" || profile.role === "staff";

  const period = toPeriod(req.nextUrl.searchParams.get("period"));
  const iso = req.nextUrl.searchParams.get("iso");
  const { data: rows, error } = await allRows<ResidualRow>((a, b) => {
    let q = supabase.from("residuals_view").select("*").order("period").order("dba_name").order("id").range(a, b);
    if (period) q = q.eq("period", period);
    if (staff && iso === "none") q = q.is("iso_partner_id", null);
    else if (staff && iso) q = q.eq("iso_partner_id", iso);
    return q;
  });
  if (error) return Response.json({ error }, { status: 500 });

  const headers = ["Period", "MID", "DBA Name", "ISO Partner", "Processor", "Line Type", "Volume", "Transactions",
    "Original Residual", "Current Residual", "Corrections", "Split %", "ISO Payout", ...(staff ? ["House Net"] : []), "Line ID"];
  const csv = toCsv(headers, rows.map((r) => [
    r.period.slice(0, 7), r.mid, r.dba_name, r.iso_partner_name ?? "Unassigned", r.processor, r.line_type, r.volume, r.transactions,
    r.original_amount, r.current_amount, r.correction_count, r.split_pct, r.iso_payout, ...(staff ? [r.house_net] : []), r.id,
  ]));
  await logEvent(supabase, "export", { kind: "residuals", period, iso: staff ? iso : profile.iso_partner_id, rows: rows.length });
  return csvResponse(csv, `residuals_${period?.slice(0, 7) ?? "all"}.csv`);
}
