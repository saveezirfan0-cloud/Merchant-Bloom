/**
 * Finds pricing terms in the text of a schedule. Rules only: every value keeps the page
 * and the words it came from, and anything not found is listed as missing, never guessed.
 */
export type PdfField = { key: string; value: string | null; page: number | null; quote: string; verified: boolean };
export const PDF_KEYS: [string, string][] = [["pct", "Percent of volume"], ["per_item", "Dollars per item"], ["monthly", "Monthly fee"], ["return_fee", "Fee per return"], ["tiers", "Item tiers"], ["tier_mode", "Tier method"], ["company_share", "Company share %"], ["effective_from", "Effective date"]];
const n = (s: string) => s.replace(/,/g, "");
const RULES: [string, RegExp, (m: RegExpExecArray) => string][] = [
  ["pct", /(\d+(?:\.\d+)?)\s?%\s*(?:of|on)?\s*(?:gross|sales|total|processing)?\s*volume/i, (m) => m[1]],
  ["pct", /(?:discount|volume|processing)\s*(?:rate|fee)?\s*[:\-–]?\s*(\d+(?:\.\d+)?)\s?%/i, (m) => m[1]],
  ["per_item", /\$?\s?(\d*\.\d+)\s*(?:per|\/|each)\s*(?:successful\s*)?(?:item|transaction|authorization|event)/i, (m) => m[1]],
  ["per_item", /(?:per[- ](?:item|transaction)|transaction fee|item fee)\s*(?:fee)?\s*[:\-–]?\s*\$\s?(\d*\.?\d+)/i, (m) => m[1]],
  ["monthly", /\$\s?([\d,]+(?:\.\d+)?)\s*(?:per|\/|a)\s*month/i, (m) => n(m[1])],
  ["monthly", /monthly\s*(?:account\s*|service\s*|platform\s*)?(?:fee|minimum|charge)?\s*[:\-–]?\s*\$\s?([\d,]+(?:\.\d+)?)/i, (m) => n(m[1])],
  ["return_fee", /return(?:ed)?(?:\s*items?|s)?(?:\s*fee)?[^$\d%\n]{0,25}\$\s?(\d+(?:\.\d+)?)/i, (m) => m[1]],
  ["tier_mode", /\b(all[- ]volume|whole volume|applies to all items|marginal|incremental|each band|only the items in)\b/i, (m) => (/marginal|incremental|each band|only/i.test(m[1]) ? "marginal" : "all_volume")],
  ["company_share", /(\d+(?:\.\d+)?)\s?%\s*(?:company|reseller|agent|partner|iso)?\s*(?:revenue\s*)?(?:share|split)/i, (m) => m[1]],
  ["company_share", /(?:revenue share|company share|residual split|reseller share)\s*[:\-–]?\s*(\d+(?:\.\d+)?)\s?%/i, (m) => m[1]],
  ["effective_from", /effective\s*(?:date|from|as of)?\s*[:\-–]?\s*((?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.? \d{1,2},? \d{4}|\d{1,2}\/\d{1,2}\/\d{4}|\d{4}-\d{2}-\d{2})/i, (m) => m[1]],
];
export function findFields(pages: string[]): { fields: PdfField[]; missing: string[] } {
  const fields: PdfField[] = [];
  for (const [key, re, val] of RULES) {
    if (fields.some((f) => f.key === key)) continue;
    for (let i = 0; i < pages.length; i++) {
      const m = re.exec(pages[i]);
      if (m) { fields.push({ key, value: val(m), page: i + 1, quote: pages[i].slice(Math.max(0, m.index - 25), m.index + m[0].length + 25).replace(/\s+/g, " ").trim(), verified: false }); break; }
    }
  }
  for (let i = 0; i < pages.length; i++) {
    const bands = [...pages[i].matchAll(/([\d,]+)\s*(?:-|–|to)\s*([\d,]+)\s*(?:items?|transactions?)?\s*[:\-–]?\s*\$\s?(\d*\.\d+)|([\d,]+)\s*(?:\+|and (?:up|above|over))\s*(?:items?|transactions?)?\s*[:\-–]?\s*\$\s?(\d*\.\d+)/gi)];
    if (bands.length > 1) {
      fields.push({ key: "tiers", value: bands.map((b) => (b[2] ? `${n(b[2])}:${b[3]}` : `+:${b[5]}`)).join(", "), page: i + 1, quote: bands.map((b) => b[0]).join("; ").slice(0, 300), verified: false }); break;
    }
  }
  // Without tiers there is no tier method to look for.
  const tiered = fields.some((f) => f.key === "tiers");
  return { fields: tiered ? fields : fields.filter((f) => f.key !== "tier_mode"), missing: PDF_KEYS.map(([k]) => k).filter((k) => !fields.some((f) => f.key === k) && (tiered || !["tiers", "tier_mode"].includes(k))) };
}
