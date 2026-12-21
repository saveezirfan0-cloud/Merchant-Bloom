"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, opt, revalidate, rpc, str } from "@/lib/form";

const VIS = ["open", "selective", "locked"] as const;

export async function createProcessor(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const name = str(fd, "name", 120);
  const visibility = str(fd, "visibility");
  if (name.length < 2) return { error: "Enter the processor name." };
  if (!VIS.includes(visibility as (typeof VIS)[number])) return { error: "Choose who can see it." };
  const supabase = await createClient();
  const { error } = await supabase.from("processors").insert({ name, visibility });
  if (error) return { error: error.code === "23505" ? "A processor with that name already exists." : error.code === "42501" ? "Only the designated owner, signed in with two-factor, can add processors." : error.message };
  revalidate("/processors");
  return { ok: `${name} added with a default program.` };
}

export async function updateProcessor(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const name = str(fd, "name", 120);
  const visibility = str(fd, "visibility");
  if (name.length < 2 || !VIS.includes(visibility as (typeof VIS)[number])) return { error: "Name and visibility are required." };
  const supabase = await createClient();
  const { data, error } = await supabase.from("processors").update({ name, visibility }).eq("id", id).select("id");
  if (error) return { error: error.code === "23505" ? "Another processor already has that name." : error.message };
  if (!data?.length) return { error: "Not permitted." };
  revalidate("/processors", "/merchants");
  return { ok: "Saved. The ID is unchanged; the old name is kept in the history." };
}

export async function createProgram(processorId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const name = str(fd, "name", 120);
  if (name.length < 2) return { error: "Enter a program name." };
  const supabase = await createClient();
  const { error } = await supabase.from("programs").insert({
    processor_id: processorId, name, category: opt(fd, "category", 60) ?? "standard", owner_only: fd.get("owner_only") === "on",
  });
  if (error) return { error: error.code === "23505" ? "That program already exists." : error.message };
  revalidate("/processors");
  return { ok: `Program ${name} added.` };
}

export async function setProgramFlag(programId: string, flag: "fixed_payout" | "needs_terms", on: boolean, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  const { data, error } = await (await createClient()).from("programs").update(flag === "needs_terms" ? { needs_terms: on } : { fixed_payout: on }).eq("id", programId).select("id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Not permitted." };
  revalidate("/processors");
  if (flag === "needs_terms") return { ok: on ? "Each account needs its own split rule. Without one its income is held." : "Accounts may use the partner's rule or default split." };
  return { ok: on ? "Fixed payout: no staff commission in this program." : "Percentage payout." };
}

export async function grantProgram(programId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const profile = str(fd, "profile_id");
  if (!profile) return { error: "Choose a staff member." };
  return rpc("grant_program_access", { p_program_id: programId, p_profile_id: profile }, "Access granted (logged).", ["/processors"]);
}

export async function revokeProgram(programId: string, profileId: string, _p: FormState): Promise<FormState> {
  await requireRole("owner");
  return rpc("revoke_program_access", { p_program_id: programId, p_profile_id: profileId }, "Access revoked.", ["/processors"]);
}
