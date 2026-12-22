import { NextRequest } from "next/server";
import { toCsv } from "@/lib/csv";
import { csvResponse, exportContext } from "@/lib/export";
import { logEvent } from "@/lib/audit";
import { allRows } from "@/lib/pages";
import { monthRange } from "@/lib/range";

export const dynamic = "force-dynamic";
type Row = { entry_type: string; entry_date: string | null; reference: string; party: string; description: string; amount: number };

export async function GET(req: NextRequest) {
  const ctx = await exportContext(["owner", "cpa"]);
  if ("error" in ctx) return ctx.error;
  const q = req.nextUrl.searchParams, r = monthRange({ from: q.get("from") ?? undefined, to: q.get("to") ?? undefined });
  const { data, error } = await allRows<Row>((a, b) => ctx.supabase.rpc("cpa_export", { p_from: r.from, p_to: r.to }).order("entry_date").order("entry_type").order("reference").order("amount").range(a, b));
  if (error) return Response.json({ error }, { status: 500 });
  await logEvent(ctx.supabase, "export", { kind: "cpa", from: r.from, to: r.to, rows: data.length });
  return csvResponse(toCsv(["Date", "Type", "Party", "Reference", "Description", "Amount USD"], data.map((x) => [x.entry_date, x.entry_type, x.party, x.reference, x.description, x.amount])), `accounting_${r.fromM}_${r.toM}.csv`);
}
