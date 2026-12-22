"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, opt, rpc, str } from "@/lib/form";

/** Puts a device at this account: a registered one by serial number (capital letters do not matter), or a new one that is added to the register first. */
export async function placeDevice(merchantId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const serial = str(fd, "serial", 60), to = str(fd, "to") === "shipped" ? "shipped" : "installed", sb = await createClient();
  if (!serial) return { error: "Enter the serial number." };
  let { data: t } = await sb.from("terminals").select("id").ilike("serial", serial.replace(/[\\%_]/g, "\\$&")).maybeSingle();
  if (!t) {
    const r = await sb.from("terminals").insert({ serial, model: opt(fd, "model", 80), status: "stock" }).select("id").single();
    if (r.error) return { error: r.error.code === "23505" ? "That serial number is already registered." : r.error.message };
    t = r.data;
  }
  return rpc("move_terminal", { p_id: t.id, p_to: to, p_on: opt(fd, "on"), p_merchant: merchantId, p_carrier: null, p_tracking: null, p_note: null, p_replacement: null }, "Recorded.", [`/merchants/${merchantId}`, "/equipment"]);
}
