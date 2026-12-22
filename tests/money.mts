/** The sums and file reading that run outside the database. No network, no records: npm run test:money */
import { checkBill, compare, evaluate, type Schedule } from "../src/lib/compare";
import { parseMoney, parseResidualCsv } from "../src/lib/csv";
import { cents, toPeriod } from "../src/lib/format";

let failures = 0;
const check = (ok: boolean, msg: string, seen?: unknown) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok ? "" : ` (${JSON.stringify(seen)})`}`); if (!ok) failures++; };
const plan = (p: Partial<Schedule> = {}): Schedule => ({ name: "A", pct: 0.2, per_item: 0.05, monthly: 20, return_fee: null, returns_apply: true, tier_mode: "none", bands: [], company_share: 80, ...p });
const month = { volume: 100000, items: 2000, returns: 0, revenue: 800 };

check(evaluate(plan(), month).company === 384, "A complete schedule leaves 384");
for (const [key, word] of [["pct", "volume"], ["per_item", "item"], ["monthly", "month"], ["company_share", "share"]] as const) {
  const o = evaluate(plan({ [key]: null }), month), r = compare([plan({ [key]: null }), plan({ name: "B", pct: 5 })], month);
  check(o.cost === null && o.missing.some((m) => m.includes(word)) && r.winner === null && !r.complete, `A blank ${key} is missing, not zero: no winner`, o);
}
check(checkBill(plan({ monthly: null }), month, 320).expected === null, "A bill is not checked against a schedule with a blank fee");
check(evaluate(plan({ monthly: 0 }), month).cost === 300, "A typed 0 is a real zero");
check(evaluate(plan({ per_item: null, tier_mode: "all_volume", bands: [{ upto: null, rate: 0.05 }] }), month).company === 384, "With tiers the single per-item fee is not needed");

check(cents(1.005) === 1.01 && cents(-1.005) === -1.01 && cents(8.575) === 8.58 && cents(0) === 0, "Half a cent rounds away from zero");
let wrong = 0;
for (let v = 1; v < 200000; v += 7) { // volume in cents at 0.35%, against whole-number arithmetic
  const exact = Number((BigInt(v) * 35n * 2n + 10000n) / 20000n) / 100;
  if (evaluate(plan({ pct: 0.35, per_item: 0, monthly: 0 }), { ...month, volume: v / 100 }).cost !== exact) wrong++;
}
check(wrong === 0, "Percentages of odd amounts match exact arithmetic", wrong);

check(parseMoney("$1,234.56") === 1234.56 && parseMoney("(12.30)") === -12.3 && parseMoney("-1,234,567") === -1234567 && parseMoney(".5") === 0.5, "US amounts are read");
check(["1.234,56", "12,50", "1,23,456", "1e3", "$", "-"].every((x) => Number.isNaN(parseMoney(x))), "Amounts that could mean two things are refused, not guessed");
check(toPeriod("202611") === "2026-11-01" && toPeriod("2026-11-15") === "2026-11-01" && toPeriod("202613") === null && toPeriod("20261115") === null, "Months are read as 2026-11 or 202611");
const f = parseResidualCsv("Provider,MID,Statement Month,Net\nAlpha,001,202611,\"12,50\"\nBeta,002,2026-10,5\n");
check(f.rows[0].processor === "Alpha" && f.rows[0].period === "2026-11-01" && f.rows[1].period === "2026-10-01" && f.rows[0].amount === null && f.problems.length === 1, "Each row keeps the processor and month it names", f.rows);

console.log(failures ? `${failures} FAILED` : "MONEY TESTS PASSED");
process.exit(failures ? 1 : 0);
