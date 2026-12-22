"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, badNumber, num, opt, revalidate, rpc, str } from "@/lib/form";

const here = (id: string) => ["/equipment", `/equipment/${id}`];
export async function addDevice(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const { error } = await (await createClient()).from("terminals").insert({ serial: str(fd, "serial", 60), model: opt(fd, "model", 80), device_type: str(fd, "device_type"), status: str(fd, "status") === "ordered" ? "ordered" : "stock" });
  if (error) return { error: error.code === "23505" ? "That serial number is already registered." : error.message };
  revalidate("/equipment");
  return { ok: "Added to the register." };
}
export async function moveDevice(id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const m = opt(fd, "merchant");
  return rpc("move_terminal", { p_id: id, p_to: str(fd, "to"), p_on: opt(fd, "on"), p_merchant: m, p_carrier: opt(fd, "carrier", 80), p_tracking: opt(fd, "tracking", 80), p_note: opt(fd, "note", 300), p_replacement: opt(fd, "replacement") }, "Recorded.", [...here(id), ...(m ? [`/merchants/${m}`] : [])]);
}
export async function addCost(id: string, merchant: string | null, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const bad = badNumber(fd, "amount");
  if (bad) return { error: bad };
  const { error } = await (await createClient()).from("terminal_costs").insert({ terminal_id: id, merchant_id: merchant, kind: str(fd, "kind"), amount: num(fd, "amount"), incurred_on: opt(fd, "incurred_on"), source_ref: str(fd, "source_ref", 200) });
  if (error) return { error: error.message };
  revalidate(...here(id));
  return { ok: "Saved." };
}
export async function disputeCost(costId: number, id: string, on: boolean, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner");
  const { data, error } = await (await createClient()).from("terminal_costs").update({ disputed: on, dispute_note: opt(fd, "note", 300) }).eq("id", costId).select("id");
  if (error || !data?.length) return { error: error?.message ?? "Not found." };
  revalidate(...here(id));
  return { ok: "Saved." };
}
