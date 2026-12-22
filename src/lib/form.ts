import "server-only";
import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";

/** Result every form action returns to <ActionForm>. */
export type FormState = { error?: string; ok?: string; data?: unknown };

export const str = (fd: FormData, key: string, max = 2000) => String(fd.get(key) ?? "").trim().slice(0, max);
export const opt = (fd: FormData, key: string, max = 2000) => str(fd, key, max) || null;
/** A comma only groups thousands, so "12,50" and "1.234,56" are refused, not guessed. The file reader (parseMoney) has the same rule. */
const toNumber = (text: string): number | null => {
  const s = text.replace(/[$\s]/g, "");
  return /^-?(\d+|\d{1,3}(,\d{3})+|(?=\.\d))(\.\d*)?$/.test(s) ? Number(s.replace(/,/g, "")) : null;
};
export const num = (fd: FormData, key: string) => toNumber(str(fd, key));
/** Says which entry is not a number. num() gives null for those, the same as for an empty field, so check first and never save a typing mistake as blank or 0. */
export function badNumber(fd: FormData, ...keys: string[]): string | null {
  const wrong = keys.map((k) => str(fd, k)).find((s) => s !== "" && toNumber(s) === null);
  return wrong === undefined ? null : `"${wrong.slice(0, 40)}" is not a number. Use digits only, such as 1250.50.`;
}

/** Calls a database function as the signed-in user (RLS + in-function checks apply). */
export async function rpc(name: string, args: Record<string, unknown>, ok: string | ((data: unknown) => string),
                          paths: string[] = []): Promise<FormState> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc(name, args);
  if (error) return { error: error.message };
  for (const p of paths) revalidatePath(p);
  return { ok: typeof ok === "function" ? ok(data) : ok, data };
}

export function revalidate(...paths: string[]) {
  for (const p of paths) revalidatePath(p);
}
/** Rows sent by <RowsEditor>. Anything that is not a list of plain rows counts as empty. */
export function rows(fd: FormData, key: string): Record<string, string | boolean>[] {
  try { const v = JSON.parse(String(fd.get(key) ?? "[]")); return Array.isArray(v) ? v.filter((x) => x && typeof x === "object").slice(0, 300) : []; } catch { return []; }
}

/** True when one of the values reads like a full account, routing or card number. Each value is checked on its own. */
export const fullNumber = (...values: (string | null)[]) => values.some((v) => /\d{8,}/.test((v ?? "").replace(/[\s-]/g, "")));
