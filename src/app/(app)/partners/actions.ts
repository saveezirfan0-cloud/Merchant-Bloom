"use server";
import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";

export type PartnerState = { error?: string; ok?: string };

function readSplit(v: FormDataEntryValue | null) {
  const n = Number(String(v ?? "").trim());
  return Number.isFinite(n) && n >= 0 && n <= 100 && String(v ?? "").trim() !== "" ? n : null;
}

export async function createPartner(_prev: PartnerState, fd: FormData): Promise<PartnerState> {
  await requireRole("owner");
  const name = String(fd.get("name") ?? "").trim();
  const code = String(fd.get("code") ?? "").trim().toUpperCase();
  const split = readSplit(fd.get("default_split_pct"));
  if (name.length < 2) return { error: "Name is required." };
  if (!/^[A-Z0-9_]{1,20}$/.test(code)) return { error: "Code must be 1–20 letters, digits or underscores." };
  if (split === null) return { error: "Split must be a number from 0 to 100." };
  const supabase = await createClient();
  const { error } = await supabase.from("iso_partners").insert({
    name, code, default_split_pct: split,
    contact_name: String(fd.get("contact_name") ?? "").trim() || null,
    contact_email: String(fd.get("contact_email") ?? "").trim() || null,
  });
  if (error) return { error: error.code === "23505" ? "That name or code is already used." : error.message };
  revalidatePath("/partners");
  return { ok: `${name} created.` };
}

export async function updatePartnerSplit(id: string, _prev: PartnerState, fd: FormData): Promise<PartnerState> {
  await requireRole("owner");
  const split = readSplit(fd.get("default_split_pct"));
  if (split === null) return { error: "0–100" };
  const supabase = await createClient();
  const { data, error } = await supabase.from("iso_partners").update({ default_split_pct: split }).eq("id", id).select("id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Not permitted" };
  revalidatePath("/partners");
  return { ok: "Saved" };
}

export async function createReferralPartner(_prev: PartnerState, fd: FormData): Promise<PartnerState> {
  await requireRole("owner");
  const name = String(fd.get("name") ?? "").trim().slice(0, 120);
  const code = String(fd.get("code") ?? "").trim().toUpperCase();
  if (!name) return { error: "Enter a name." };
  if (!/^[A-Z0-9_]{1,20}$/.test(code)) return { error: "Code: 1–20 letters, digits or _." };
  const supabase = await createClient();
  const { error } = await supabase.from("referral_partners").insert({
    name, code,
    contact_name: String(fd.get("contact_name") ?? "").trim() || null,
    contact_email: String(fd.get("contact_email") ?? "").trim() || null,
  });
  if (error) return { error: error.code === "23505" ? "That name or code is already used." : error.message };
  revalidatePath("/partners");
  return { ok: `Added ${name}.` };
}

/** Name and color shown on that partner's portal and on their merchants' portal. */
export async function saveBrand(id: string, _prev: PartnerState, fd: FormData): Promise<PartnerState> {
  await requireRole("owner");
  const name = String(fd.get("brand_name") ?? "").trim().slice(0, 60) || null, color = String(fd.get("brand_color") ?? "");
  const { data, error } = await (await createClient()).from("iso_partners").update({ brand_name: name, brand_color: name && /^#[0-9a-f]{6}$/i.test(color) ? color : null }).eq("id", id).select("id");
  if (error) return { error: error.message };
  if (!data?.length) return { error: "Not permitted" };
  revalidatePath("/partners");
  return { ok: "Branding saved." };
}
