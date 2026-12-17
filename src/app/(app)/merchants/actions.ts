"use server";
import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { z } from "zod";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";

export type FormState = { error?: string; fieldErrors?: Record<string, string> };

const optional = z.string().trim().transform((v) => (v === "" ? null : v));
const schema = z.object({
  mid: z.string().trim().min(4, "MID must be at least 4 characters").max(30),
  dba_name: z.string().trim().min(2, "DBA name is required").max(120),
  legal_name: optional,
  iso_partner_id: optional,
  processor: optional,
  status: z.enum(["pending", "active", "inactive", "closed"]),
  split_pct_override: z.string().trim().transform((v, ctx) => {
    if (v === "") return null;
    const n = Number(v);
    if (Number.isNaN(n) || n < 0 || n > 100) {
      ctx.addIssue({ code: "custom", message: "Split must be between 0 and 100" });
      return z.NEVER;
    }
    return n;
  }),
  contact_name: optional,
  contact_email: optional.refine((v) => v === null || /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(v), "Invalid email"),
  contact_phone: optional,
  city: optional,
  state: optional,
  opened_on: optional,
  notes: optional,
});

function parse(formData: FormData) {
  const raw = Object.fromEntries(Object.keys(schema.shape).map((k) => [k, String(formData.get(k) ?? "")]));
  return schema.safeParse(raw);
}

function fieldErrors(error: z.ZodError) {
  const out: Record<string, string> = {};
  for (const issue of error.issues) out[String(issue.path[0])] ??= issue.message;
  return out;
}

export async function createMerchant(_prev: FormState, formData: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const parsed = parse(formData);
  if (!parsed.success) return { error: "Please fix the highlighted fields.", fieldErrors: fieldErrors(parsed.error) };

  const supabase = await createClient();
  const { data, error } = await supabase.from("merchants").insert(parsed.data).select("id").single();
  if (error) return { error: error.code === "23505" ? "A merchant with this MID already exists." : error.message };
  revalidatePath("/merchants");
  redirect(`/merchants/${data.id}`);
}

export async function updateMerchant(id: string, _prev: FormState, formData: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const parsed = parse(formData);
  if (!parsed.success) return { error: "Please fix the highlighted fields.", fieldErrors: fieldErrors(parsed.error) };

  const supabase = await createClient();
  const { data, error } = await supabase.from("merchants").update(parsed.data).eq("id", id).select("id");
  if (error) return { error: error.code === "23505" ? "A merchant with this MID already exists." : error.message };
  if (!data?.length) return { error: "You don't have permission to edit this merchant." };
  revalidatePath(`/merchants/${id}`);
  revalidatePath("/merchants");
  redirect(`/merchants/${id}`);
}
