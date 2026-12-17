"use server";
import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { parseResidualCsv } from "@/lib/csv";
import { fileFingerprint } from "@/lib/hash";
import { toPeriod } from "@/lib/format";
import { allowRate } from "@/lib/audit";

export type ImportState = {
  error?: string;
  result?: {
    status: "ok" | "duplicate_file";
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
  const { data, error } = await supabase.rpc("import_residuals", {
    p_file_name: file.name,
    p_file_sha256: fileFingerprint(text),
    p_processor: processor,
    p_period: period,
    p_rows: parsed.rows,
  });
  if (error) return { error: error.message, fileName: file.name };

  revalidatePath("/imports");
  revalidatePath("/residuals");
  revalidatePath("/dashboard");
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
