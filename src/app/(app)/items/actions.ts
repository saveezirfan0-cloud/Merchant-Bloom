"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, rpc, str } from "@/lib/form";
import { parseMoney, parseRecords } from "@/lib/csv";
import { splitPayee } from "@/lib/people";

export async function addRate(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "rate");
  if (bad) return { error: bad };
  const p = splitPayee(str(fd, "payee")), rate = num(fd, "rate");
  if (!p.payee_id) return { error: "Choose who is paid." };
  if (!rate || rate <= 0) return { error: "Enter the dollars per item." };
  const { error } = await (await createClient()).from("item_rates").insert({ program_id: str(fd, "program_id"), merchant_id: opt(fd, "merchant_id"), ...p, rate, effective_from: str(fd, "effective_from"), effective_to: opt(fd, "effective_to") });
  if (error) return { error: error.message };
  revalidate("/items");
  return { ok: "Rate approved." };
}
export async function endRate(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const { error } = await (await createClient()).from("item_rates").update({ effective_to: str(fd, "effective_to") }).eq("id", id);
  if (error) return { error: error.message };
  revalidate("/items");
  return { ok: "End date set." };
}
export async function importItems(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const file = fd.get("file");
  if (!(file instanceof File) || !file.size || file.size > 8_000_000) return { error: "Choose the item CSV (up to 8 MB)." };
  const { headers, records } = parseRecords(await file.text());
  const col = (...names: string[]) => headers.find((h) => names.includes(h.toLowerCase().replace(/[^a-z]/g, "")));
  const c = { item: col("item", "itemid", "transactionid", "reference", "trace"), mid: col("mid", "merchantid"), status: col("status", "result"), amount: col("amount", "amountusd"), date: col("date", "settledon", "transactiondate") };
  if (!c.item || !c.mid || !c.status || !c.date) return { error: "The file needs item, mid, status and date columns." };
  const rows = records.map((r) => ({ item: r[c.item!], mid: r[c.mid!], status: r[c.status!].toLowerCase().replace(/[\s-]+/g, "_"), amount: c.amount ? parseMoney(r[c.amount]) : null, date: r[c.date!] }));
  return rpc("import_items", { p_processor_id: str(fd, "processor_id"), p_rows: rows, p_source: "file" }, (d) => {
    const x = d as { new: number; duplicates: number; released: number; held: number; errors: number; net_payout: number };
    return `${x.new} new item(s), $${Number(x.net_payout).toFixed(2)} credited. ${x.released ? `${x.released} earlier held item(s) released. ` : ""}${x.duplicates} already counted, ${x.held} held, ${x.errors} could not be read.`;
  }, ["/items"]);
}
