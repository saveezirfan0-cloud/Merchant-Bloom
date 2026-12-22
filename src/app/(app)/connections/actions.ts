"use server";
import { requireRole } from "@/lib/auth";
import { type FormState, badNumber, num, opt, rpc, str } from "@/lib/form";

export async function saveRoute(programId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "every");
  if (bad) return { error: bad };
  return rpc("set_connection_route", { p_program_id: programId, p_route: str(fd, "route"), p_live: str(fd, "live"), p_api: str(fd, "api"), p_every: num(fd, "every") ?? 35, p_fallback: opt(fd, "fallback", 500) }, "Saved.", ["/connections"]);
}
export async function markTested(programId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("mark_route_tested", { p_program_id: programId, p_evidence: str(fd, "evidence", 500) }, "Test recorded.", ["/connections"]);
}
