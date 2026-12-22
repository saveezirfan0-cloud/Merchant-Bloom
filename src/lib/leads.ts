import type { Tone } from "@/components/ui";

export const PIPELINE = ["lead", "qualified", "documents_pending", "submitted", "approved", "installed", "first_settled_sale", "first_matched_residual"];
export const OFF_PATH = ["on_hold", "declined", "withdrawn", "closed"];
export const stageTone = (s: string): Tone =>
  OFF_PATH.slice(1).includes(s) ? "red" : s === "on_hold" ? "amber" : s === "first_matched_residual" ? "green" : "blue";
