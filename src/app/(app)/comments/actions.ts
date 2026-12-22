"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, revalidate, str } from "@/lib/form";

const TYPES = ["processor", "program", "schedule", "merchant", "partner", "residual", "case", "lead"];

export async function addComment(_p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner");
  if (!s.isPrivateOwner) return { error: "My Comments needs the designated owner signed in with two-factor." };
  const entity_type = str(fd, "entity_type");
  const entity_id = str(fd, "entity_id", 200);
  const body = str(fd, "body", 8000);
  if (!TYPES.includes(entity_type) || !entity_id || !body) return { error: "Choose what the comment is about and write it." };
  const supabase = await createClient();
  const { error } = await supabase.from("owner_comments").insert({ entity_type, entity_id, body });
  if (error) return { error: error.message };
  revalidate("/comments");
  return { ok: "Saved privately." };
}

export async function editComment(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  const s = await requireRole("owner");
  if (!s.isPrivateOwner) return { error: "Not available." };
  const archive = str(fd, "op") === "archive";
  const supabase = await createClient();
  const { data, error } = await supabase.from("owner_comments")
    .update(archive ? { archived_at: new Date().toISOString() } : { body: str(fd, "body", 8000) })
    .eq("id", id).select("id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Not found." };
  revalidate("/comments");
  return { ok: archive ? "Archived (all versions kept)." : "Saved as a new version." };
}
