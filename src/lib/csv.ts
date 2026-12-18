import Papa from "papaparse";

/** One residual row after header mapping and value parsing. */
export type ResidualRow = {
  row: number; // 1-based line number in the file (header = 1)
  mid: string;
  dba_name: string;
  volume: number | null;
  transactions: number | null;
  amount: number | null;
  /** Optional line type, so one MID can have several legitimate lines in a month. */
  line_type: string;
};

export type ParseResult = {
  rows: ResidualRow[];
  columns: Partial<Record<Field, string>>;
  missingRequired: Field[];
  problems: { row: number; message: string }[];
};

type Field = "mid" | "dba_name" | "volume" | "transactions" | "amount" | "line_type";

/** Header aliases so processor exports with different column names still map. */
const ALIASES: Record<Field, string[]> = {
  mid: ["mid", "merchant id", "merchant_id", "merchantid", "merchant number", "merchant #", "merchant no"],
  dba_name: ["dba", "dba name", "dba_name", "merchant name", "merchant", "business name", "name"],
  volume: ["volume", "sales volume", "net volume", "gross volume", "processing volume", "net sales"],
  transactions: ["transactions", "transaction count", "txn count", "txns", "# transactions", "count", "items"],
  amount: ["residual", "net residual", "residual amount", "residual_amount", "amount", "payout", "net revenue", "net income"],
  line_type: ["line type", "line_type", "type", "category", "fee type", "fee category", "residual type", "revenue type",
    "charge type", "line item", "item type", "description"],
};
const REQUIRED: Field[] = ["mid", "amount"];

const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9#]+/g, " ").trim();

/** Line endings / trailing whitespace normalised so the hash identifies the content, not the editor. */
export function normalizeCsvText(text: string): string {
  return text.replace(/^\uFEFF/, "").replace(/\r\n?/g, "\n").trim();
}

/** "$1,234.56" -> 1234.56, "(12.30)" -> -12.3, "" -> null, garbage -> NaN */
export function parseMoney(value: unknown): number | null {
  if (value === null || value === undefined) return null;
  let s = String(value).trim();
  if (s === "") return null;
  let negative = false;
  if (/^\(.*\)$/.test(s)) {
    negative = true;
    s = s.slice(1, -1);
  }
  s = s.replace(/[$£€,\s]/g, "");
  if (s.startsWith("-")) {
    negative = !negative;
    s = s.slice(1);
  }
  if (!/^\d*\.?\d+$/.test(s)) return Number.NaN;
  const n = Number(s);
  return Math.round((negative ? -n : n) * 100) / 100;
}

export function parseResidualCsv(text: string): ParseResult {
  const parsed = Papa.parse<Record<string, string>>(normalizeCsvText(text), {
    header: true,
    skipEmptyLines: "greedy",
    transformHeader: (h) => h.trim(),
  });

  const headers = parsed.meta.fields ?? [];
  const columns: Partial<Record<Field, string>> = {};
  for (const field of Object.keys(ALIASES) as Field[]) {
    const hit = headers.find((h) => ALIASES[field].includes(norm(h)));
    if (hit) columns[field] = hit;
  }
  const missingRequired = REQUIRED.filter((f) => !columns[f]);
  const problems: { row: number; message: string }[] = [];
  if (missingRequired.length) return { rows: [], columns, missingRequired, problems };

  const rows: ResidualRow[] = [];
  parsed.data.forEach((record, i) => {
    const row = i + 2;
    const get = (f: Field) => (columns[f] ? (record[columns[f]!] ?? "").trim() : "");
    const mid = get("mid");
    const amount = parseMoney(get("amount"));
    const volume = parseMoney(get("volume"));
    const txRaw = get("transactions").replace(/,/g, "");
    const transactions = txRaw === "" ? null : Number.parseInt(txRaw, 10);

    if (!mid) problems.push({ row, message: "Missing MID" });
    if (amount === null || Number.isNaN(amount)) problems.push({ row, message: `Invalid residual amount "${get("amount")}"` });

    rows.push({
      row,
      mid,
      dba_name: get("dba_name") || mid,
      volume: volume === null || Number.isNaN(volume) ? null : volume,
      transactions: transactions === null || Number.isNaN(transactions) ? null : transactions,
      amount: amount === null || Number.isNaN(amount) ? null : amount,
      line_type: normalizeLineType(get("line_type")),
    });
  });
  return { rows, columns, missingRequired, problems };
}

/** "  Monthly   FEE " -> "monthly fee"; blank -> "residual" (the database applies the same rule). */
export function normalizeLineType(v: string | null | undefined): string {
  const t = (v ?? "").replace(/\s+/g, " ").trim().toLowerCase().slice(0, 60);
  return t || "residual";
}

/** "monthly fee" -> "Monthly fee" for display. */
export function lineTypeLabel(v: string | null | undefined): string {
  const t = normalizeLineType(v);
  return t[0].toUpperCase() + t.slice(1);
}

/** Serialise rows to CSV with a header; values are quoted when needed. */
export function toCsv(headers: string[], rows: (string | number | null | undefined)[][]): string {
  const esc = (v: string | number | null | undefined) => {
    if (v === null || v === undefined) return "";
    const s = String(v);
    // Neutralise spreadsheet formula injection in exported text.
    const safe = /^[=+\-@\t\r]/.test(s) && Number.isNaN(Number(s)) ? `'${s}` : s;
    return /[",\n]/.test(safe) ? `"${safe.replace(/"/g, '""')}"` : safe;
  };
  return [headers, ...rows].map((r) => r.map(esc).join(",")).join("\n") + "\n";
}
