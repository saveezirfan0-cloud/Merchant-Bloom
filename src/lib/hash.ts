import "server-only";
import { createHash } from "node:crypto";
import { normalizeCsvText } from "@/lib/csv";

/** Fingerprint of a CSV's content (line endings / BOM / surrounding whitespace ignored). */
export function fileFingerprint(text: string): string {
  return createHash("sha256").update(normalizeCsvText(text)).digest("hex");
}
