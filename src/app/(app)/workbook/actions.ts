"use server";
import { requirePrivateOwner, requireRole } from "@/lib/auth";
import { env } from "@/lib/env";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { type FormState, badNumber, num, revalidate, rpc, str } from "@/lib/form";
import { refreshSheet, sheetsReady } from "@/lib/server/drive";

export async function decideRow(id: number, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  const action = str(fd, "action"), value = action === "comment" ? { comment: str(fd, "comment", 1000) } : action === "rollback" ? { version: str(fd, "version") } : action === "edit" ? Object.fromEntries([...fd.keys()].filter((k) => k.startsWith("c:")).map((k) => [k.slice(2), str(fd, k, 2000)]).filter(([k, v]) => v !== str(fd, `was:${k}`, 2000))) : null;
  return rpc("decide_sheet_row", { p_id: id, p_action: action, p_value: value }, "Saved.", ["/workbook"]);
}
export async function saveSource(id: string | null, _p: FormState, fd: FormData): Promise<FormState> {
  await requirePrivateOwner();
  const bad = badNumber(fd, "every_hours");
  if (bad) return { error: bad };
  const file = str(fd, "file_ref", 300), columns = str(fd, "columns", 2000).split(",").map((c) => c.trim()).filter(Boolean);
  const row = { name: str(fd, "name", 120), file_ref: /\/d\/([\w-]+)/.exec(file)?.[1] ?? file, tab: str(fd, "tab", 100), key_column: str(fd, "key_column", 100), columns, every_hours: num(fd, "every_hours") ?? 24, enabled: fd.get("enabled") === "on" };
  const sb = await createClient(), { error } = id ? await sb.from("sheet_sources").update(row).eq("id", id) : await sb.from("sheet_sources").insert(row);
  if (error) return { error: error.message };
  revalidate("/workbook");
  return { ok: "Saved." };
}
export async function refreshNow(id: string, _p: FormState): Promise<FormState> {
  await requirePrivateOwner();
  if (!sheetsReady() || !env.hasServiceRoleKey()) return { error: "The Google key is missing on the server. The last accepted version stays in use." };
  const admin = createAdminClient(), { data } = await admin.from("sheet_sources").select("*").eq("id", id).maybeSingle();
  if (!data) return { error: "Not found." };
  const r = await refreshSheet(admin, data);
  revalidate("/workbook");
  return r.problem ? { error: `${r.problem} The last accepted version stays in use.` } : { ok: "Read. Differences are listed below for review." };
}
