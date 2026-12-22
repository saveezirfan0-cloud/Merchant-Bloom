"use server";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { type FormState, opt, revalidate, str } from "@/lib/form";

const TERMINAL = ["ordered", "installed", "replaced", "returned", "lost"];

export async function addContact(merchantId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const full_name = str(fd, "full_name", 120);
  if (!full_name) return { error: "Enter the contact's name." };
  const supabase = await createClient();
  const { error } = await supabase.from("merchant_contacts").insert({
    merchant_id: merchantId, full_name, role: str(fd, "role", 40) || "primary", email: opt(fd, "email", 200), phone: opt(fd, "phone", 40),
  });
  if (error) return { error: error.message };
  revalidate(`/merchants/${merchantId}`);
  return { ok: "Contact added." };
}

export async function removeContact(merchantId: string, id: string, _p: FormState): Promise<FormState> {
  await requireRole("owner", "staff");
  const supabase = await createClient();
  const { error } = await supabase.from("merchant_contacts").delete().eq("id", id).eq("merchant_id", merchantId);
  if (error) return { error: error.message };
  revalidate(`/merchants/${merchantId}`);
  return { ok: "Removed." };
}

export async function addTerminal(merchantId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const serial = str(fd, "serial", 60);
  if (!serial) return { error: "Enter the serial number." };
  const status = str(fd, "status");
  const supabase = await createClient();
  const { error } = await supabase.from("terminals").insert({
    merchant_id: merchantId, serial, model: opt(fd, "model", 80), status: TERMINAL.includes(status) ? status : "installed",
    installed_on: opt(fd, "installed_on"),
  });
  if (error) return { error: error.message };
  revalidate(`/merchants/${merchantId}`);
  return { ok: "Terminal added." };
}

export async function setTerminalStatus(merchantId: string, id: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const status = str(fd, "status");
  if (!TERMINAL.includes(status)) return { error: "Choose a status." };
  const supabase = await createClient();
  const removed = ["returned", "lost", "replaced"].includes(status) ? new Date().toISOString().slice(0, 10) : null;
  const { error } = await supabase.from("terminals").update({ status, removed_on: removed }).eq("id", id).eq("merchant_id", merchantId);
  if (error) return { error: error.message };
  revalidate(`/merchants/${merchantId}`);
  return { ok: "Saved." };
}
