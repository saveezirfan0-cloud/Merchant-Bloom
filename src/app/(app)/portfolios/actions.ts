"use server";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { parseMoney, parseRecords } from "@/lib/csv";
import { type FormState, badNumber, num, opt, revalidate, str } from "@/lib/form";

export async function addPortfolio(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "asking_price", "attrition_pct", "monthly_cost");
  if (bad) return { error: bad };
  const price = num(fd, "asking_price");
  if (!price || price <= 0) return { error: "Enter the asking price." };
  const { data, error } = await (await createClient()).from("portfolios").insert({ name: str(fd, "name", 200), asking_price: price, attrition_pct: num(fd, "attrition_pct") ?? 1.5, monthly_cost: num(fd, "monthly_cost") ?? 0, notes: opt(fd, "notes", 2000) }).select("id").single();
  if (error) return { error: error.message };
  redirect(`/portfolios/${data.id}`);
}
const yes = (v: string | undefined) => /^(y|yes|true|1|verified|confirmed)$/i.test((v ?? "").trim());
/** Accounts arrive as the seller states them. "Verified" is set by the owner, on evidence, never by the file. */
export async function importAccounts(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const file = fd.get("file");
  if (!(file instanceof File) || !file.size || file.size > 4_000_000) return { error: "Choose the seller's CSV (up to 4 MB)." };
  const { headers, records } = parseRecords(await file.text()), col = (...n: string[]) => headers.find((h) => n.includes(h.toLowerCase().replace(/[^a-z]/g, "")));
  const c = { mid: col("mid", "merchantid"), dba: col("dba", "dbaname", "merchant", "name"), amt: col("monthlyresidual", "residual", "income", "monthlyincome"), tr: col("transferright", "assignable", "transferable") };
  if (!c.mid || !c.dba || !c.amt) return { error: "The file needs MID, DBA name and monthly residual columns." };
  const rows = [], bad: number[] = [], seen = new Set<string>();
  for (const [i, r] of records.entries()) { const mid = r[c.mid]?.trim(), amount = parseMoney(r[c.amt]); if (!mid || !r[c.dba]?.trim() || amount === null || seen.has(mid)) { bad.push(i + 2); continue; } seen.add(mid); rows.push({ portfolio_id: id, mid, dba_name: r[c.dba].trim().slice(0, 200), monthly_residual: amount, transfer_right: c.tr ? yes(r[c.tr]) : false }); }
  if (!rows.length) return { error: "No usable rows in this file." };
  const { error } = await (await createClient()).from("portfolio_accounts").upsert(rows, { onConflict: "portfolio_id,mid", ignoreDuplicates: true });
  if (error) return { error: error.message };
  revalidate(`/portfolios/${id}`);
  return { ok: `${rows.length} account(s) read.${bad.length ? ` Rows not used: ${bad.slice(0, 10).join(", ")}.` : ""}` };
}
export async function setAccount(id: string, accountId: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const verified = fd.get("verified") === "on", evidence = opt(fd, "evidence", 500);
  if (verified && !evidence) return { error: "Say what proves the income." };
  const { error } = await (await createClient()).from("portfolio_accounts").update({ verified, transfer_right: fd.get("transfer_right") === "on", evidence }).eq("id", accountId);
  if (error) return { error: error.message };
  revalidate(`/portfolios/${id}`);
  return { ok: "Saved." };
}
export async function deletePortfolio(id: string): Promise<void> {
  await requireRole("owner");
  await (await createClient()).from("portfolios").delete().eq("id", id);
  revalidate("/portfolios"); redirect("/portfolios");
}
