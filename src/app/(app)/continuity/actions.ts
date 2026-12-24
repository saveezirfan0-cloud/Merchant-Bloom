"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, rpc, str } from "@/lib/form";

const add = async (table: string, row: Record<string, unknown>, ok: string): Promise<FormState> => {
  const { error } = await (await createClient()).from(table).insert(row);
  if (error) return { error: error.message };
  revalidate("/continuity", "/overview");
  return { ok };
};
export async function addContact(_p: FormState, fd: FormData) {
  await requireRole("owner");
  return add("continuity_contacts", { area: str(fd, "area", 120), primary_name: str(fd, "primary_name", 120), standby_name: str(fd, "standby_name", 120), how_to_reach: str(fd, "how_to_reach", 300), instructions: opt(fd, "instructions", 1000) }, "Added.");
}
export async function removeContact(id: number): Promise<void> {
  await requireRole("owner");
  await (await createClient()).from("continuity_contacts").delete().eq("id", id);
  revalidate("/continuity");
}
export async function addAbsence(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const starts_on = str(fd, "starts_on"), ends_on = str(fd, "ends_on"), profile_id = str(fd, "profile_id"), backup_to = str(fd, "backup_to");
  if (profile_id === backup_to) return { error: "Choose someone else as cover." };
  if (ends_on < starts_on) return { error: "The last day is before the first." };
  return add("staff_absences", { profile_id, backup_to, starts_on, ends_on, note: opt(fd, "note", 300) }, "Saved. Open work moves to the cover on the first day.");
}
export async function handOver(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  return rpc("reassign_work", { p_from: str(fd, "from"), p_to: str(fd, "to"), p_reason: str(fd, "reason", 300) }, "Open work moved now. The history of each item is kept.", ["/continuity", "/cases", "/tasks"]);
}
export async function recordRehearsal(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const bad = badNumber(fd, "minutes");
  if (bad) return { error: bad };
  const kind = str(fd, "kind"), items = fd.getAll("step").map(String);
  return add("rehearsals", { kind, backup_ref: opt(fd, "backup_ref", 200), minutes: num(fd, "minutes"), passed: str(fd, "passed") === "yes", result: str(fd, "result", 2000), checklist: items }, "Recorded.");
}
