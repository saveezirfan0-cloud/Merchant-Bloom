"use server";
import { requireRole } from "@/lib/auth";
import { type FormState, opt, rpc, str } from "@/lib/form";

const paths = ["/exceptions", "/residuals", "/dashboard", "/statements"];

export async function resolveException(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const action = str(fd, "action");
  return rpc("resolve_exception", { p_exception_id: id, p_action: action, p_note: str(fd, "note", 500), p_merchant_id: opt(fd, "merchant_id") },
    (d) => { const r = d as { still_held?: string | null; status: string }; return r.still_held ? `Recorded. The line is still held: ${r.still_held.replace(/_/g, " ")}.` : "Resolved."; }, paths);
}

export async function decideAmbiguous(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("decide_ambiguous_row", { p_exception_id: id, p_decision: str(fd, "decision"), p_line_id: opt(fd, "line_id"), p_note: str(fd, "note", 500) },
    "Decision recorded.", paths);
}

export async function approveLayoutFromException(processorId: string, headers: string[], programId: string | null, source: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("approve_layout", { p_processor_id: processorId, p_headers: headers, p_mapping: {}, p_amount_unit: str(fd, "amount_unit") || "dollars", p_note: str(fd, "note", 500), p_program_id: programId, p_source: source },
    (v) => `Mapping version ${v} approved. ${source === "api" ? "The next pull uses it." : "Import the file again."}`, paths);
}

export async function publishPeriod(processorId: string, period: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("publish_period", { p_processor_id: processorId, p_period: period },
    (d) => `${(d as { published: number }).published} line(s) published to partners.`, paths);
}

export async function allocatePeriod(processorId: string, period: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("allocate_period", { p_processor_id: processorId, p_period: period },
    (d) => { const r = d as { lines_allocated: number; partial_month_held: number }; return `${r.lines_allocated} line(s) allocated by split rules${r.partial_month_held ? `, ${r.partial_month_held} held (partial month)` : ""}.`; }, paths);
}
