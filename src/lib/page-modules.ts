import type { MODULES } from "@/lib/lists";

type Module = (typeof MODULES)[number];

/** Which module permission opens each area for an employee; any one of the list is enough. An area that is not here is shared by all staff.
 *  The database applies the same rules to the data, so this only decides what is shown. */
const PAGES: Record<string, readonly Module[]> = {
  "/dashboard": ["residuals"], "/residuals": ["residuals"], "/statements": ["residuals"], "/imports": ["residuals"], "/exceptions": ["residuals"], "/rules": ["residuals"],
  "/items": ["residuals"], "/questions": ["residuals"], "/workbook": ["residuals"], "/migration": ["residuals"], "/activity": ["residuals"],
  "/approvals": ["residuals", "merchants"],
  "/merchants": ["merchants"], "/companies": ["merchants"], "/contacts": ["merchants"],
  "/partners": ["partners"],
  "/cases": ["cases"], "/mailbox": ["cases"],
  "/leads": ["applications"], "/applications": ["applications"],
  "/money": ["money"], "/payouts": ["money"], "/bank-register": ["money"],
  "/signing": ["documents"], "/vault": ["documents"], "/agreements": ["documents"],
  "/pricing": ["pricing"], "/rates": ["pricing"],
  "/equipment": ["equipment"],
};

/** `held` is null for everyone except staff, who are not limited by module. */
export function mayOpen(path: string, held: readonly string[] | null): boolean {
  if (!held) return true;
  const need = PAGES[`/${path.split("/")[1] ?? ""}`];
  return !need || need.some((m) => held.includes(m));
}
