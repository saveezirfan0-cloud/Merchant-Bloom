"use server";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, str } from "@/lib/form";
import { checkBill, compare, type Schedule, type Volumes } from "@/lib/compare";
import { PDF_KEYS, type PdfField } from "@/lib/pdf-fields";

/** The result is worked out again here, so what is stored always follows from the inputs. */
export async function saveComparison(name: string, schedules: Schedule[], volumes: Volumes): Promise<FormState> {
  await requireRole("owner");
  if (name.trim().length < 2) return { error: "Name this comparison." };
  if (!Array.isArray(schedules) || schedules.length > 6 || JSON.stringify(schedules).length > 20_000) return { error: "Compare up to six schedules." };
  const r = compare(schedules, volumes);
  const { error } = await (await createClient()).from("comparisons").insert({ name: name.trim().slice(0, 120), inputs: { schedules, volumes }, results: r, complete: r.complete });
  if (error) return { error: error.message };
  revalidate("/compare");
  return { ok: "Saved." };
}
/** The accepted schedule against a real bill. The expected amount is worked out here from the saved terms. */
export async function addBill(comparisonId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "billed", "volume", "items", "returns");
  if (bad) return { error: bad };
  const sb = await createClient(), name = str(fd, "schedule", 200), month = str(fd, "month"), billed = num(fd, "billed");
  const { data } = await sb.from("comparisons").select("inputs").eq("id", comparisonId).maybeSingle();
  const terms = (data?.inputs as { schedules: Schedule[] } | undefined)?.schedules.find((s) => s.name === name);
  if (!terms) return { error: "Choose the accepted schedule." };
  if (!/^\d{4}-\d{2}$/.test(month) || billed === null) return { error: "Enter the month and the amount billed." };
  const tiered = terms.tier_mode !== "none";
  if ((terms.pct && num(fd, "volume") === null) || ((tiered || terms.per_item) && num(fd, "items") === null)) return { error: "Enter the volume and items on the bill." };
  const volumes: Volumes = { volume: num(fd, "volume") ?? 0, items: num(fd, "items") ?? 0, returns: num(fd, "returns") ?? 0, revenue: 0 };
  const r = checkBill(terms, volumes, billed);
  if (r.expected === null) return { error: `The schedule is not complete: ${r.missing.join("; ")}.` };
  const { error } = await sb.from("bill_checks").insert({ comparison_id: comparisonId, schedule_name: name, period: `${month}-01`, volumes, expected: r.expected, billed, bill_ref: str(fd, "bill_ref", 300) });
  if (error) return { error: error.code === "23505" ? "That month is already checked for this schedule." : error.message };
  revalidate("/compare");
  return { ok: r.difference === 0 ? "The bill matches the schedule." : `The bill is $${Math.abs(r.difference!).toFixed(2)} ${r.difference! > 0 ? "above" : "below"} the schedule.` };
}
export async function deleteComparison(id: string): Promise<void> {
  await requireRole("owner");
  await (await createClient()).from("comparisons").delete().eq("id", id);
  revalidate("/compare");
}
/** Only what was read is stored. The PDF itself never leaves the owner's browser. */
export async function savePdf(x: { file_name: string; sha256: string; pages: number; used_ocr: boolean; fields: PdfField[]; missing: string[]; supersedes: string | null }): Promise<FormState> {
  await requireRole("owner");
  const ok = new Set(PDF_KEYS.map(([k]) => k));
  const { data, error } = await (await createClient()).from("pdf_extractions").insert({
    file_name: x.file_name.slice(0, 200), file_sha256: x.sha256, pages: x.pages, used_ocr: x.used_ocr, supersedes: x.supersedes || null, missing: x.missing.filter((m) => ok.has(m)),
    fields: x.fields.filter((f) => ok.has(f.key)).map((f) => ({ key: f.key, value: f.value?.slice(0, 300) ?? null, page: f.page, quote: f.quote.slice(0, 400), verified: false })) }).select("id").single();
  if (error) return { error: error.message };
  redirect(`/compare/pdf/${data.id}`);
}
export async function verifyPdf(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const sb = await createClient();
  const { data } = await sb.from("pdf_extractions").select("fields, missing, status").eq("id", id).maybeSingle();
  if (!data) return { error: "Not found." };
  if (data.status === "verified") return { error: "Already verified." };
  const fields = data.fields as PdfField[], keys = [...fields.map((f) => f.key), ...(data.missing as string[])], out: PdfField[] = [], missing: string[] = [];
  for (const k of keys) {
    const was = fields.find((f) => f.key === k), value = opt(fd, `v_${k}`, 300), source = str(fd, `s_${k}`, 300), absent = fd.get(`a_${k}`) === "on", checked = fd.get(`c_${k}`) === "on";
    if (absent) out.push({ key: k, value: null, page: null, quote: "The owner confirmed that the schedule does not state this", verified: true });
    else if (was) out.push({ ...was, value, quote: value === was.value ? was.quote : `Corrected by the owner: ${source || "see the PDF"} (read as ${was.value})`, verified: checked && value !== null });
    else if (value && source) out.push({ key: k, value, page: null, quote: `Entered by the owner: ${source}`, verified: checked });
    else missing.push(k);
  }
  const done = fd.get("decision") === "verify";
  if (done && (missing.length || out.some((f) => !f.verified))) {
    await sb.from("pdf_extractions").update({ fields: out, missing }).eq("id", id); revalidate(`/compare/pdf/${id}`);
    return { error: `Check every value first.${missing.length ? ` Still missing: ${missing.map((m) => PDF_KEYS.find(([k]) => k === m)?.[1]).join(", ")}.` : ""}` };
  }
  const { error } = await sb.from("pdf_extractions").update({ fields: out, missing, status: done ? "verified" : "draft" }).eq("id", id);
  if (error) return { error: error.message };
  revalidate(`/compare/pdf/${id}`, "/compare");
  return { ok: done ? "Verified. You can now use it in a comparison." : "Saved as a draft." };
}
