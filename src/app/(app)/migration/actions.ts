"use server";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { parseMoney, parseRecords } from "@/lib/csv";
import { type FormState, badNumber, num, opt, revalidate, rpc, str } from "@/lib/form";
import { toPeriod } from "@/lib/format";
import { splitPayee } from "@/lib/people";

export async function addBatch(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const { data, error } = await (await createClient()).from("migration_batches").insert({ name: str(fd, "name", 200), source: str(fd, "source", 200), notes: opt(fd, "notes", 2000) }).select("id").single();
  if (error) return { error: error.message };
  redirect(`/migration/${data.id}`);
}
export async function addItem(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const bad = badNumber(fd, "source_total", "source_rows");
  if (bad) return { error: bad };
  const period = toPeriod(str(fd, "period")), import_id = opt(fd, "import_id"), gap_reason = opt(fd, "gap_reason", 300), source_total = num(fd, "source_total");
  if (!period) return { error: "Choose the month." };
  if (!import_id && !gap_reason && source_total === null) return { error: "Enter the total from the old records, or say why the month is missing." };
  const row = { batch_id: id, processor_id: str(fd, "processor_id"), period, source_file: opt(fd, "source_file", 300), source_rows: num(fd, "source_rows"), source_total, import_id, gap_reason };
  const sb = await createClient();
  if (import_id) {
    const { data: imp } = await sb.from("residual_imports").select("processor_id, period").eq("id", import_id).maybeSingle();
    if (!imp || imp.processor_id !== row.processor_id || imp.period !== period) return { error: "That import is for another processor or month." };
  }
  const { error } = await sb.from("migration_items").upsert(row, { onConflict: "batch_id,processor_id,period" });
  if (error) return { error: error.message };
  revalidate(`/migration/${id}`);
  return { ok: "Saved." };
}
/** Totals from the old spreadsheets: kind (mid, partner or cash), key, amount, and processor for mid and cash. */
export async function loadLegacy(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const period = toPeriod(str(fd, "period")), file = fd.get("file");
  if (!period) return { error: "Choose the month." };
  if (!(file instanceof File) || !file.size || file.size > 4_000_000) return { error: "Choose the CSV with the old totals (up to 4 MB)." };
  const { headers, records } = parseRecords(await file.text()), col = (n: string) => headers.find((h) => h.trim().toLowerCase() === n);
  const c = { kind: col("kind"), key: col("key"), amount: col("amount"), processor: col("processor") };
  if (!c.kind || !c.key || !c.amount) return { error: "The file needs kind, key, amount and processor columns." };
  const sb = await createClient(); const { data: procs } = await sb.from("processors").select("id, name");
  const rows = [], bad: string[] = [], seen = new Set<string>();
  for (const [i, r] of records.entries()) {
    const kind = r[c.kind].trim().toLowerCase(), key = r[c.key].trim(), amount = parseMoney(r[c.amount]), p = c.processor ? procs?.find((x) => x.name.toLowerCase() === r[c.processor!].trim().toLowerCase()) : undefined;
    const why = !["mid", "partner", "cash"].includes(kind) ? "kind" : !key ? "key" : amount === null ? "amount" : kind !== "partner" && !p ? "processor" : seen.has(`${kind}|${p?.id}|${key}`) ? "repeated" : null;
    if (why) { bad.push(`row ${i + 2} (${why})`); continue; }
    seen.add(`${kind}|${p?.id}|${key}`); rows.push({ batch_id: id, kind, processor_id: kind === "partner" ? null : p!.id, period, key, amount });
  }
  // All or nothing: a half-loaded month would show false differences.
  if (bad.length) return { error: `Nothing was loaded. Fix ${bad.slice(0, 8).join(", ")}${bad.length > 8 ? ` and ${bad.length - 8} more` : ""}.` };
  if (!rows.length) return { error: "The file has no rows." };
  const { error: d } = await sb.from("legacy_totals").delete().eq("batch_id", id).eq("period", period);
  if (d) return { error: d.message };
  const { error } = await sb.from("legacy_totals").insert(rows);
  if (error) return { error: `${error.message} Load the file again.` };
  revalidate(`/migration/${id}`);
  return { ok: `${rows.length} total(s) loaded for this month.` };
}
export async function acceptClose(id: string, period: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("accept_parallel_close", { p_batch_id: id, p_period: period, p_note: str(fd, "note", 500) }, "Accepted: both systems agree for this month.", [`/migration/${id}`]);
}
export async function openingBalance(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "amount");
  if (bad) return { error: bad };
  const p = splitPayee(str(fd, "payee")), amount = num(fd, "amount"), before = toPeriod(str(fd, "before"));
  if (amount === null || !before) return { error: "Enter the month and the amount." };
  return rpc("set_opening_balance", { p_kind: p.payee_kind, p_payee_id: p.payee_id, p_before: before, p_amount: amount }, "Opening balance recorded.", [`/migration/${id}`, "/money"]);
}
export async function rollback(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("rollback_migration", { p_batch_id: id, p_reason: str(fd, "reason", 500) }, (d) => `Rolled back. ${(d as { imports_voided: number }).imports_voided} import(s) voided.`, [`/migration/${id}`, "/imports"]);
}
export async function signOff(id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("sign_off_migration", { p_batch_id: id }, "Signed off.", [`/migration/${id}`]);
}
