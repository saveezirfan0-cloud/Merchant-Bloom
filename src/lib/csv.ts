import Papa from "papaparse";
import { cents as wholeCents, toPeriod } from "@/lib/format";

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
  /** The processor's own stable ID for the line, when the file has one. */
  source_line_id?: string;
  /** When the row was earned, if the file says so. The database reads it and refuses dates outside the month. */
  earned_at?: string;
  /** What the row itself says. The database refuses rows for another processor or month. */
  processor?: string;
  period?: string;
};

export type ParseResult = {
  rows: ResidualRow[];
  columns: Partial<Record<Field, string>>;
  missingRequired: Field[];
  problems: { row: number; message: string }[];
  /** Original header row, kept with the import as the layout signature. */
  headers: string[];
  /** "cents" when the amount column is in cents (e.g. "net_cents"). */
  amountUnit: "dollars" | "cents";
};

type Field = "mid" | "dba_name" | "volume" | "transactions" | "amount" | "amount_cents" | "line_type" | "source_line_id" | "earned_at" | "processor" | "period";

/** Header aliases so processor exports with different column names still map. */
const ALIASES: Record<Field, string[]> = {
  mid: ["mid", "merchant id", "merchant_id", "merchantid", "merchant number", "merchant #", "merchant no", "account", "account number", "account id"],
  dba_name: ["dba", "dba name", "dba_name", "merchant name", "merchant", "business name", "name"],
  volume: ["volume", "sales volume", "net volume", "gross volume", "processing volume", "net sales"],
  transactions: ["transactions", "transaction count", "txn count", "txns", "# transactions", "count", "items"],
  amount: ["residual", "net residual", "residual amount", "residual_amount", "amount", "payout", "net revenue", "net income", "net usd", "net", "amount usd"],
  amount_cents: ["net cents", "amount cents", "residual cents", "cents"],
  source_line_id: ["line id", "line ref", "line reference", "reference", "ref", "transaction id", "record id", "item id", "source id"],
  processor: ["processor", "processor name", "provider"],
  period: ["month", "period", "statement month", "residual month", "statement period"],
  earned_at: ["earned at", "earned on", "earned date", "earning date", "activity date"],
  line_type: ["line type", "line_type", "type", "category", "fee type", "fee category", "residual type", "revenue type",
    "charge type", "line item", "item type", "description"],
};
const REQUIRED: Field[] = ["mid", "amount"];

const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9#]+/g, " ").trim();

/** Line endings / trailing whitespace normalised so the hash identifies the content, not the editor. */
export function normalizeCsvText(text: string): string {
  return text.replace(/^\uFEFF/, "").replace(/\r\n?/g, "\n").trim();
}

/** "$1,234.56" -> 1234.56, "(12.30)" -> -12.3, "" -> null, garbage -> NaN. A comma only groups thousands, so "1.234,56" and "12,50" are refused, not guessed. */
export function parseMoney(value: unknown): number | null {
  if (value === null || value === undefined) return null;
  let s = String(value).trim();
  if (s === "") return null;
  let negative = false;
  if (/^\(.*\)$/.test(s)) {
    negative = true;
    s = s.slice(1, -1);
  }
  s = s.replace(/[$£€\s]/g, "");
  if (s.startsWith("-")) {
    negative = !negative;
    s = s.slice(1);
  }
  if (!/^(\d*|\d{1,3}(,\d{3})+)(\.\d+)?$/.test(s) || s === "") return Number.NaN;
  const n = Number(s.replace(/,/g, ""));
  return wholeCents(negative ? -n : n);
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
  // An amount in cents satisfies the amount requirement.
  const amountUnit: "dollars" | "cents" = !columns.amount && columns.amount_cents ? "cents" : "dollars";
  if (amountUnit === "cents") columns.amount = columns.amount_cents;
  const missingRequired = REQUIRED.filter((f) => !columns[f]);
  const problems: { row: number; message: string }[] = [];
  if (missingRequired.length) return { rows: [], columns, missingRequired, problems, headers, amountUnit };

  const rows: ResidualRow[] = [];
  parsed.data.forEach((record, i) => {
    const row = i + 2;
    const get = (f: Field) => (columns[f] ? (record[columns[f]!] ?? "").trim() : "");
    const mid = get("mid");
    const raw = parseMoney(get("amount"));
    const amount = raw === null || Number.isNaN(raw) || amountUnit === "dollars" ? raw : Math.round(raw) / 100;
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
      ...(get("source_line_id") ? { source_line_id: get("source_line_id").slice(0, 120) } : {}),
      ...(get("earned_at") ? { earned_at: get("earned_at").slice(0, 40) } : {}),
      ...(get("processor") ? { processor: get("processor").slice(0, 120) } : {}),
      ...(toPeriod(get("period")) ? { period: toPeriod(get("period"))! } : {}),
    });
  });
  return { rows, columns, missingRequired, problems, headers, amountUnit };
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
    return /[",\r\n]/.test(safe) ? `"${safe.replace(/"/g, '""')}"` : safe;
  };
  return [headers, ...rows].map((r) => r.map(esc).join(",")).join("\n") + "\n";
}

/** Generic CSV -> list of records keyed by normalised header ("net_usd" -> "net usd"). */
export function parseRecords(text: string): { headers: string[]; records: Record<string, string>[] } {
  const parsed = Papa.parse<Record<string, string>>(normalizeCsvText(text), { header: true, skipEmptyLines: "greedy", transformHeader: (h) => norm(h) });
  return { headers: parsed.meta.fields ?? [], records: parsed.data.map((r) => Object.fromEntries(Object.entries(r).map(([k, v]) => [k, String(v ?? "").trim()]))) };
}

const pick = (r: Record<string, string>, names: string[]) => { for (const n of names) if (r[n] !== undefined && r[n] !== "") return r[n]; return ""; };

/** Account file: processor, MID (as text), location, partner code, split, house approval. */
export function parseAccountsCsv(text: string) {
  return parseRecords(text).records.map((r, i) => ({
    row: i + 2,
    processor: pick(r, ["processor", "provider"]),
    mid: pick(r, ["mid", "merchant id", "account"]),
    dba_name: pick(r, ["dba", "dba name", "merchant name", "name"]),
    location: pick(r, ["location", "site", "store"]),
    partner: pick(r, ["partner", "iso", "iso partner", "partner code"]),
    split_pct: pick(r, ["split pct", "split", "split %", "partner split"]),
    house_approved: pick(r, ["house approved", "house"]),
  }));
}

/** Deposit file: processor, month, reference, amount. */
export function parseDepositsCsv(text: string) {
  return parseRecords(text).records.map((r, i) => {
    const cents = pick(r, ["amount cents", "net cents"]);
    const amt = cents ? (parseMoney(cents) ?? Number.NaN) / 100 : parseMoney(pick(r, ["amount usd", "amount", "deposit", "net usd"]));
    return {
      row: i + 2,
      processor: pick(r, ["processor", "provider"]),
      period: pick(r, ["month", "period"]),
      reference: pick(r, ["reference", "ref", "deposit id", "trace"]),
      amount: amt,
      received_on: pick(r, ["date", "received on", "deposit date"]),
    };
  });
}
