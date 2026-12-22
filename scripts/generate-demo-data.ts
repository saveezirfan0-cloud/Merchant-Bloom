/**
 * Generates 100% synthetic demo data (no real merchants, people or MIDs):
 *   supabase/seed.sql      – ISO partners, merchants, 6 months of imported residuals, sample corrections
 *   samples/*.csv          – files for the live demo (fresh month, re-export, bad rows)
 *
 * Deterministic: re-running produces identical output.
 *   npm run demo:generate
 */
import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { normalizeCsvText, toCsv } from "../src/lib/csv";

const root = join(__dirname, "..");

// ---- deterministic PRNG -----------------------------------------------------
let seed = 20261217;
const rand = () => {
  seed = (seed * 1664525 + 1013904223) % 4294967296;
  return seed / 4294967296;
};
const pick = <T,>(arr: T[]) => arr[Math.floor(rand() * arr.length)];
const between = (a: number, b: number) => a + rand() * (b - a);
const uuidFrom = (label: string) => {
  const h = createHash("sha256").update(label).digest("hex");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-a${h.slice(17, 20)}-${h.slice(20, 32)}`;
};
const sha = (text: string) => createHash("sha256").update(normalizeCsvText(text)).digest("hex");
const q = (v: string | number | null | undefined) =>
  v === null || v === undefined ? "null" : typeof v === "number" ? String(v) : `'${String(v).replace(/'/g, "''")}'`;

// ---- partners ---------------------------------------------------------------
const partners = [
  { code: "ALPHA", name: "Alpha Payments Group (demo)", split: 40, contact: "Avery Demo", email: "alpha.contact@example.com" },
  { code: "BETA", name: "Beta Merchant Services (demo)", split: 35, contact: "Blake Sample", email: "beta.contact@example.com" },
  { code: "GAMMA", name: "Gamma Card Solutions (demo)", split: 45, contact: "Casey Test", email: "gamma.contact@example.com" },
].map((p) => ({ ...p, id: uuidFrom(`partner:${p.code}`) }));

// ---- merchants --------------------------------------------------------------
const first = ["Maple", "Harbor", "Copper", "Juniper", "Summit", "Lantern", "Willow", "Granite", "Orchard", "Bluebird",
  "Cedar", "Riverbend", "Sunset", "Ironwood", "Meadow", "Pioneer", "Saffron", "Tidewater", "Aspen", "Driftwood"];
const second = ["Bakery", "Auto Care", "Dental Studio", "Coffee House", "Pet Supply", "Fitness", "Florist", "Hardware",
  "Taqueria", "Books", "Laundry", "Salon", "Pharmacy", "Bistro", "Cycle Shop", "Print Shop", "Market", "Vet Clinic"];
const cities: [string, string][] = [["Springfield", "IL"], ["Riverton", "WY"], ["Fairview", "TX"], ["Greenville", "SC"],
  ["Madison", "WI"], ["Franklin", "TN"], ["Clinton", "NJ"], ["Salem", "OR"], ["Georgetown", "KY"], ["Ashland", "OH"]];
const processors = ["Northline Processing", "Harbor Pay"];

type Merchant = {
  id: string; mid: string; dba: string; legal: string; partner: (typeof partners)[number] | null;
  processor: string; status: string; override: number | null; city: string; state: string; opened: string;
  baseVolume: number; rate: number;
};
const used = new Set<string>();
const merchants: Merchant[] = [];
const assignment = [...Array(14).fill(0), ...Array(13).fill(1), ...Array(7).fill(2)];
assignment.forEach((pIdx, i) => {
  let dba = "";
  do dba = `${pick(first)} ${pick(second)}`; while (used.has(dba));
  used.add(dba);
  const mid = `8${String(41000000000 + i * 7919 + Math.floor(rand() * 900)).padStart(11, "0")}`;
  const [city, state] = pick(cities);
  const month = 1 + Math.floor(rand() * 12);
  merchants.push({
    id: uuidFrom(`merchant:${mid}`), mid, dba, legal: `${dba} LLC`, partner: partners[pIdx],
    processor: processors[i % 2], status: i % 17 === 16 ? "inactive" : "active",
    override: i % 9 === 4 ? 50 : null, city, state,
    opened: `20${22 + Math.floor(rand() * 4)}-${String(month).padStart(2, "0")}-${String(1 + Math.floor(rand() * 27)).padStart(2, "0")}`,
    baseVolume: Math.round(between(18000, 420000)), rate: between(0.0016, 0.0042),
  });
});

// ---- residual files ---------------------------------------------------------
const HEADERS = ["MID", "DBA Name", "Volume", "Transactions", "Net Residual"];
const months = ["2026-06", "2026-07", "2026-08", "2026-09", "2026-10", "2026-11"];
// Two MIDs that exist only in processor files (arrive as UNASSIGNED merchants)
const strays = [
  { mid: "899000000101", dba: "Nightjar Records (unassigned demo)", processor: processors[0], baseVolume: 52000, rate: 0.003 },
  { mid: "899000000202", dba: "Quartz Tailoring (unassigned demo)", processor: processors[1], baseVolume: 31000, rate: 0.0028 },
];

function buildFile(month: string, processor: string, monthIndex: number) {
  const rows: (string | number)[][] = [];
  for (const m of [...merchants, ...strays]) {
    if (m.processor !== processor) continue;
    if ("status" in m && m.status === "inactive" && monthIndex > 3) continue;
    const seasonal = 1 + 0.06 * Math.sin((monthIndex + 2) / 1.7);
    const volume = Math.round(m.baseVolume * seasonal * between(0.9, 1.1) * 100) / 100;
    const txns = Math.round(volume / between(38, 95));
    const residual = Math.round(volume * m.rate * between(0.93, 1.07) * 100) / 100;
    rows.push([m.mid, m.dba, volume.toFixed(2), txns, residual.toFixed(2)]);
  }
  return { csv: toCsv(HEADERS, rows), rows };
}

const sql: string[] = [];
sql.push(`-- Synthetic demo data for Merchant Bloom CRM. Generated by scripts/generate-demo-data.ts — do not edit by hand.
-- Every company, person and MID below is fictional.
-- Run AFTER the migrations, as the postgres user (Supabase SQL editor or psql).
begin;
`);
sql.push(`insert into public.iso_partners (id, code, name, default_split_pct, contact_name, contact_email) values`);
sql.push(partners.map((p) => `  (${q(p.id)}, ${q(p.code)}, ${q(p.name)}, ${p.split}, ${q(p.contact)}, ${q(p.email)})`).join(",\n") + "\non conflict (id) do nothing;\n");
sql.push(`insert into public.merchants (id, mid, dba_name, legal_name, iso_partner_id, processor, status, split_pct_override, contact_name, contact_email, city, state, opened_on) values`);
sql.push(merchants.map((m, i) => `  (${q(m.id)}, ${q(m.mid)}, ${q(m.dba)}, ${q(m.legal)}, ${q(m.partner?.id ?? null)}, ${q(m.processor)}, ${q(m.status)}, ${q(m.override)}, ${q(`Owner ${i + 1}`)}, ${q(`merchant${i + 1}@example.com`)}, ${q(m.city)}, ${q(m.state)}, ${q(m.opened)})`).join(",\n") + "\non conflict (id) do nothing;\n");

months.forEach((month, mi) => {
  for (const processor of processors) {
    const { csv, rows } = buildFile(month, processor, mi);
    const fileName = `${processor.toLowerCase().replace(/\s+/g, "-")}_residuals_${month}.csv`;
    const json = JSON.stringify(rows.map((r, idx) => ({
      row: idx + 2, mid: r[0], dba_name: r[1], volume: Number(r[2]), transactions: r[3], amount: Number(r[4]),
    })));
    sql.push(`select public.import_residuals(${q(fileName)}, ${q(sha(csv))}, ${q(processor)}, '${month}-01', ${q(json)}::jsonb);`);
  }
});

// Sample corrections (original amounts stay untouched)
const c1 = merchants[2], c2 = merchants[15]; // both active in Oct–Nov
sql.push(`
-- Example corrections: the original imported amount is preserved; the correction is a new row.
insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
select id, 0, round(original_amount - 42.50, 2), 'Processor chargeback adjustment issued after statement close (demo)'
  from public.residual_lines where mid = ${q(c1.mid)} and period = '2026-10-01';
insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
select id, 0, round(original_amount + 18.75, 2), 'Missed interchange rebate per processor credit memo (demo)'
  from public.residual_lines where mid = ${q(c2.mid)} and period = '2026-11-01';
`);

// ---- V5.3: registry, referral partner, pipeline, money, pricing -------------
const referral = { id: uuidFrom("referral:RIVER"), code: "RIVER", name: "Riverside Referrals (demo)" };
const refMerchants = [merchants[0], merchants[5]];
const leadRows = [
  ["Kestrel Coffee Cart (demo lead)", "web", "lead"],
  ["Larkspur Nail Bar (demo lead)", "referral", "qualified"],
  ["Osprey Tire & Lube (demo lead)", "event", "documents_pending"],
  ["Peregrine Deli (demo lead)", "referral", "submitted"],
  ["Wren Yoga Loft (demo lead)", "web", "on_hold"],
] as const;
sql.push(`
-- V5.3 registry: the processors the imports created stay open to staff; one private
-- processor is visible only to the designated owner (with two-factor).
update public.processors set visibility = 'open' where name in (${processors.map(q).join(", ")});
insert into public.processors (id, name, visibility) values (${q(uuidFrom("processor:private"))}, 'Private Rail (demo, owner only)', 'locked')
on conflict (id) do nothing;

-- Referral partner credited on two merchants (a share on top of the ISO split).
insert into public.referral_partners (id, code, name, contact_name, contact_email)
values (${q(referral.id)}, ${q(referral.code)}, ${q(referral.name)}, 'Riley Sample', 'river.contact@example.com')
on conflict (id) do nothing;
update public.merchants set referral_partner_id = ${q(referral.id)} where id in (${refMerchants.map((m) => q(m.id)).join(", ")});
insert into public.split_rules (id, name, merchant_id, effective_from, partial_month)
values ${refMerchants.map((m) => `(${q(uuidFrom(`rule:${m.mid}`))}, ${q(`${m.dba}: ISO + referral (demo)`)}, ${q(m.id)}, '2026-06-01', 'whole_month')`).join(",\n       ")}
on conflict (id) do nothing;
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis)
select r.id, s.seq, s.kind, s.payee, s.pct, 'remainder'
  from public.split_rules r
  join public.merchants m on m.id = r.merchant_id
  cross join lateral (values (1, 'iso', m.iso_partner_id, 40.0), (2, 'referral', ${q(referral.id)}::uuid, 10.0)) s(seq, kind, payee, pct)
 where r.id in (${refMerchants.map((m) => q(uuidFrom(`rule:${m.mid}`))).join(", ")})
   and not exists (select 1 from public.split_rule_steps x where x.rule_id = r.id);

-- Pipeline: a few leads at different stages.
insert into public.leads (id, dba_name, source, contact_name, contact_email)
values ${leadRows.map(([n, src], i) => `(${q(uuidFrom(`lead:${i}`))}, ${q(n)}, ${q(src)}, ${q(`Lead Contact ${i + 1}`)}, ${q(`lead${i + 1}@example.com`)})`).join(",\n       ")}
on conflict (id) do nothing;
${leadRows.map(([, , stage], i) => stage === "lead" ? "" : `update public.leads set stage = ${q(stage)} where id = ${q(uuidFrom(`lead:${i}`))};`).filter(Boolean).join("\n")}
update public.leads set next_action = 'Collect voided check', next_action_due = '2026-12-28', documents_due = 'Voided check, ID'
 where id = ${q(uuidFrom("lead:2"))};

-- Deposits for November: one processor matches its statement, the other is short.
insert into public.deposits (processor_id, period, reference, amount, received_on, file_name)
select p.id, '2026-11-01', 'DEP-' || upper(substr(md5(p.name), 1, 6)) || '-1126',
       round(t.total - case when p.name = ${q(processors[1])} then 5 else 0 end, 2), '2026-12-05', 'bank_deposits_2026-11.csv'
  from public.processors p
  join (select processor_id, sum(original_amount) total from public.residual_lines
         where period = '2026-11-01' and not held group by processor_id) t on t.processor_id = p.id
 where p.name in (${processors.map(q).join(", ")})
on conflict do nothing;

-- Pricing: tiered schedule (2,400 units cost 2,700; reference 1.20 → 2,880; saves 180).
insert into public.pricing_schedules (id, name, processor_id, mode, bands, reference_rate, effective_from)
select ${q(uuidFrom("pricing:tiered"))}, 'Standard tiered (demo)', p.id, 'marginal',
       '[{"upto":1000,"rate":1.20},{"upto":2000,"rate":1.10},{"upto":null,"rate":1.00}]'::jsonb, 1.20, '2026-01-01'
  from public.processors p where p.name = ${q(processors[0])}
on conflict (id) do nothing;

-- Payee paperwork: Alpha is fully verified; Beta still has documents outstanding.
insert into public.payee_documents (payee_kind, payee_id, doc_type, file_name)
select 'iso', ${q(partners[0].id)}, d, 'alpha_' || d || '_demo.pdf' from unnest(array['id', 'agreement', 'w9', 'bank_proof']) d
 where not exists (select 1 from public.payee_documents where payee_id = ${q(partners[0].id)});
update public.payee_documents set status = 'verified', verified_at = now() where payee_id = ${q(partners[0].id)};
insert into public.payee_documents (payee_kind, payee_id, doc_type, file_name)
select 'iso', ${q(partners[1].id)}, 'agreement', 'beta_agreement_demo.pdf'
 where not exists (select 1 from public.payee_documents where payee_id = ${q(partners[1].id)});
insert into public.payee_bank_accounts (payee_kind, payee_id, bank_name, account_last4)
select 'iso', ${q(partners[0].id)}, 'Demo Community Bank', '4321'
 where not exists (select 1 from public.payee_bank_accounts where payee_id = ${q(partners[0].id)});
update public.payee_bank_accounts set status = 'verified', verification_method = 'Call-back to number on signed agreement (demo)', verified_at = now()
 where payee_id = ${q(partners[0].id)};

commit;
`);

mkdirSync(join(root, "supabase"), { recursive: true });
writeFileSync(join(root, "supabase", "seed.sql"), sql.join("\n"));

// ---- live demo sample files (December 2026, not yet imported) -------------
mkdirSync(join(root, "samples"), { recursive: true });
const dec = buildFile("2026-12", processors[0], 6);
writeFileSync(join(root, "samples", "1_northline_residuals_2026-12.csv"), dec.csv);

// Same data re-exported by the processor: different column order/format, so the
// file hash differs, but every row is still caught as a duplicate.
const reexport = toCsv(
  ["Merchant Name", "Merchant ID", "Net Residual", "Sales Volume", "Txn Count"],
  dec.rows.map((r) => [r[1], r[0], `$${Number(r[4]).toLocaleString("en-US", { minimumFractionDigits: 2 })}`, r[2], r[3]]),
);
writeFileSync(join(root, "samples", "2_northline_residuals_2026-12_REEXPORT.csv"), reexport);

const bad = toCsv(HEADERS, [
  [merchants[0].mid, merchants[0].dba, "1200.00", 30, "abc"],
  ["", "Row With No MID", "500.00", 10, "3.10"],
  ["899000000303", "Brand New Merchant (demo)", "8000.00", 120, "(14.20)"],
  [merchants[1].mid, merchants[1].dba, "2000.00", 40, "$1,234.56"],
]);
writeFileSync(join(root, "samples", "3_harbor_residuals_2026-12_with_errors.csv"), bad);

// V5.3 acceptance files (synthetic, from the brief) for walking through the scenarios.
mkdirSync(join(root, "samples", "v53"), { recursive: true });

console.log(`Generated seed.sql (${partners.length} partners, ${merchants.length} merchants, ${months.length * processors.length} imports) and 3 sample CSVs.`);
