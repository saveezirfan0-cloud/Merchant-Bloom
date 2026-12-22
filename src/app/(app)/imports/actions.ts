"use server";
import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { parseAccountsCsv, parseDepositsCsv, parseResidualCsv } from "@/lib/csv";
import { type FormState, rpc, str } from "@/lib/form";
import { fileFingerprint } from "@/lib/hash";
import { toPeriod } from "@/lib/format";
import { allowRate } from "@/lib/audit";

export type ImportState = {
  error?: string;
  result?: {
    status: "ok" | "duplicate_file" | "layout_changed";
    held?: number;
    held_amount?: number;
    revisions?: number;
    ambiguous?: number;
    missing_rows?: number;
    missing_expected?: number;
    control_total?: number;
    layout_version?: number | null;
    expected_headers?: string[];
    found_headers?: string[];
    import_id: string;
    file_name?: string;
    imported_at?: string;
    message?: string;
    total_rows?: number;
    inserted?: number;
    duplicates?: number;
    errors?: number;
    new_merchants?: number;
    inserted_amount?: number;
  };
  fileName?: string;
};

const MAX_BYTES = 8 * 1024 * 1024;

export async function importResiduals(_prev: ImportState, formData: FormData): Promise<ImportState> {
  await requireRole("owner", "staff");
  const file = formData.get("file");
  const processor = String(formData.get("processor") ?? "").trim();
  const period = toPeriod(String(formData.get("period") ?? ""));

  if (!(file instanceof File) || file.size === 0) return { error: "Choose a CSV file to import." };
  if (file.size > MAX_BYTES) return { error: "File is larger than 8 MB. Split it and import in parts." };
  if (!/\.csv$/i.test(file.name)) return { error: "Only .csv files are supported." };
  if (!processor) return { error: "Enter the processor this file came from." };
  if (!period) return { error: "Choose the residual month." };

  const text = await file.text();
  const parsed = parseResidualCsv(text);
  if (parsed.missingRequired.length) {
    return { error: `Could not find required column(s): ${parsed.missingRequired.map((c) => (c === "mid" ? "MID" : "Residual amount")).join(", ")}. Accepted headers include "MID"/"Merchant ID" and "Residual"/"Net Residual"/"Amount".` };
  }
  if (!parsed.rows.length) return { error: "The file has no data rows." };

  const supabase = await createClient();
  if (!(await allowRate(supabase, "import", 30, 600))) return { error: "Too many imports in a short time. Wait a few minutes and try again." };
  const { data, error } = await supabase.rpc("import_statement", {
    p_file_name: file.name,
    p_file_sha256: fileFingerprint(text),
    p_processor: processor,
    p_period: period,
    p_rows: parsed.rows,
    p_meta: {
      headers: parsed.headers,
      mapping: parsed.columns,
      amount_unit: parsed.amountUnit,
      partial: formData.get("partial") === "on",
      ...(formData.get("program_id") ? { program_id: String(formData.get("program_id")) } : {}),
      // The original file is kept with the import as evidence (up to 2 MB of text).
      ...(text.length <= 2_000_000 ? { original: text } : {}),
    },
  });
  if (error) {
    // The designated owner hears that a file came in from a processor nobody registered. Its rows are not kept.
    if (error.message.startsWith("Unknown processor")) await supabase.rpc("report_refused_file", { p_file_name: file.name, p_headers: parsed.headers, p_processor: processor });
    return { error: error.message, fileName: file.name };
  }

  revalidatePath("/imports");
  revalidatePath("/residuals");
  revalidatePath("/dashboard");
  revalidatePath("/exceptions");
  return { result: data as ImportState["result"], fileName: file.name };
}

export type VoidState = { error?: string; ok?: string };

export async function voidImport(importId: string, _prev: VoidState, fd: FormData): Promise<VoidState> {
  await requireRole("owner");
  const reason = String(fd.get("reason") ?? "").trim().slice(0, 500);
  if (reason.length < 3) return { error: "Give a short reason (it goes in the audit log)." };
  if (fd.get("confirm") !== "on") return { error: "Tick the box to confirm." };
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("void_import", { p_import_id: importId, p_reason: reason });
  if (error) return { error: error.message };
  revalidatePath("/imports");
  revalidatePath(`/imports/${importId}`);
  revalidatePath("/residuals");
  revalidatePath("/dashboard");
  const n = (data as { lines_voided?: number } | null)?.lines_voided ?? 0;
  return { ok: `Import voided. ${n} line${n === 1 ? "" : "s"} excluded from totals; nothing was deleted.` };
}

export async function importAccounts(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const file = fd.get("file");
  if (!(file instanceof File) || file.size === 0 || file.size > MAX_BYTES) return { error: "Choose the account CSV (up to 8 MB)." };
  const rows = parseAccountsCsv(await file.text());
  if (!rows.length) return { error: "The file has no rows." };
  if (rows.some((r) => !r.processor || !r.mid)) return { error: "Every row needs a processor and a MID." };
  return rpc("import_accounts", { p_rows: rows }, (d) => {
    const r = d as { created: number; updated: number; errors: { row: number; message: string }[] };
    return `${r.created} account(s) created, ${r.updated} updated${r.errors.length ? `; ${r.errors.length} row(s) skipped: ${r.errors.map((e) => `row ${e.row} ${e.message}`).join("; ")}` : ""}.`;
  }, ["/merchants", "/imports"]);
}

export async function importDeposits(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const file = fd.get("file");
  if (!(file instanceof File) || file.size === 0 || file.size > MAX_BYTES) return { error: "Choose the deposit CSV (up to 8 MB)." };
  const rows = parseDepositsCsv(await file.text());
  const bad = rows.find((r) => !r.processor || !toPeriod(r.period) || !r.reference || r.amount === null || Number.isNaN(r.amount));
  if (!rows.length || bad) return { error: bad ? `Row ${bad.row} needs processor, month, reference and amount.` : "The file has no rows." };
  const received = str(fd, "received_on", 10), undated = rows.find((r) => !r.received_on);
  if (undated && !received) return { error: `Row ${undated.row} has no date. Add a date column, or enter the date the bank received these deposits.` };
  const byProc = new Map<string, typeof rows>();
  for (const r of rows) byProc.set(r.processor, [...(byProc.get(r.processor) ?? []), r]);
  let added = 0, dupes = 0;
  const problems: string[] = [];
  for (const [proc, list] of byProc) {
    const res = await rpc("import_deposits", {
      p_processor: proc, p_file_name: file.name,
      p_rows: list.map((r) => ({ period: toPeriod(r.period), reference: r.reference, amount: r.amount, received_on: r.received_on || received })),
    }, "ok", ["/money"]);
    if (res.error) return res;
    const d = res.data as { inserted: number; duplicates: number; problems: { reference: string; message: string }[] };
    added += d.inserted; dupes += d.duplicates; problems.push(...d.problems.map((x) => `${x.reference}: ${x.message}`));
  }
  const done = `${added} deposit(s) recorded${dupes ? `, ${dupes} already on file (skipped)` : ""}.`;
  return problems.length ? { error: `${done} Not recorded: ${problems.join("; ")}` } : { ok: done };
}

export async function approveLayout(processorId: string, headers: string[], _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("approve_layout", { p_processor_id: processorId, p_headers: headers, p_mapping: {}, p_amount_unit: str(fd, "amount_unit") || "dollars", p_note: str(fd, "note", 500) },
    (v) => `Mapping version ${v} approved. Re-import the file.`, ["/imports", "/exceptions"]);
}

export async function closeRefusedFile(id: number, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("close_refused_file", { p_id: id }, "Closed.", ["/imports"]);
}
