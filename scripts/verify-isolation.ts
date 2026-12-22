/**
 * Proves ISO isolation at the API level — bypassing the web app entirely.
 * Signs in as each demo ISO partner with the public anon key (exactly what a
 * curious partner could do from their browser console) and tries to read the
 * other partner's merchant and residuals by id.
 *
 *   npm run verify:isolation
 */
import { config } from "dotenv";
import { createClient } from "@supabase/supabase-js";

config({ path: ".env.local" });
config();

const url = process.env.NEXT_PUBLIC_SUPABASE_URL!;
const anon = (process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ?? process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY)!;
const password = process.env.DEMO_PASSWORD || "BloomDemo!2026";
let failures = 0;

function check(ok: boolean, msg: string) {
  console.log(`${ok ? "PASS" : "FAIL"}  ${msg}`);
  if (!ok) failures++;
}

async function signIn(email: string) {
  const c = createClient(url, anon, { auth: { persistSession: false } });
  const { error } = await c.auth.signInWithPassword({ email, password });
  if (error) throw new Error(`${email}: ${error.message}`);
  return c;
}

async function main() {
  const alpha = await signIn("iso.alpha.demo@example.com");
  const beta = await signIn("iso.beta.demo@example.com");

  const { data: alphaMerchants } = await alpha.from("partner_merchants").select("id, mid, dba_name, iso_partner_id");
  const { data: betaMerchants } = await beta.from("partner_merchants").select("id, mid, dba_name, iso_partner_id");
  const { data: alphaLines } = await alpha.from("residual_lines").select("id").limit(1);
  const { data: betaLines } = await beta.from("residual_lines").select("id").limit(1);
  if (!alphaMerchants?.length || !betaMerchants?.length) throw new Error("Seed data missing");

  const alphaPartners = new Set(alphaMerchants.map((m) => m.iso_partner_id));
  const betaPartners = new Set(betaMerchants.map((m) => m.iso_partner_id));
  check(alphaPartners.size === 1 && betaPartners.size === 1 && [...alphaPartners][0] !== [...betaPartners][0],
    `Alpha lists ${alphaMerchants.length} merchants, Beta lists ${betaMerchants.length}; no overlap`);

  const target = betaMerchants[0];
  const r1 = await alpha.from("partner_merchants").select("*").eq("id", target.id);
  check(!r1.error && r1.data?.length === 0, `Alpha → GET /rest/v1/partner_merchants?id=eq.${target.id} (Beta's "${target.dba_name}") returns []`);
  const r2 = await alpha.from("partner_merchants").select("*").eq("mid", target.mid);
  check(r2.data?.length === 0, `Alpha → lookup by Beta's MID ${target.mid} returns []`);
  const r3 = await alpha.from("residual_lines").select("*").eq("id", betaLines![0].id);
  check(r3.data?.length === 0, "Alpha → Beta's residual line by id returns []");
  const r4 = await beta.from("residuals_view").select("*").eq("id", alphaLines![0].id);
  check(r4.data?.length === 0, "Beta → Alpha's residual (report view) by id returns []");

  const r5 = await alpha.from("merchants").select("id").limit(1);
  check(!r5.error && r5.data?.length === 0, "Alpha → the full merchants table, with its internal fields, returns []");

  const w1 = await alpha.from("merchants").update({ dba_name: "hijacked" }).eq("id", alphaMerchants[0].id).select();
  check((w1.data?.length ?? 0) === 0, "Alpha → PATCH its own merchant changes nothing (read-only)");
  const w2 = await alpha.from("merchants").insert({ mid: "999999999", dba_name: "rogue" });
  check(!!w2.error, "Alpha → POST new merchant is rejected");
  const w3 = await alpha.rpc("import_residuals", { p_file_name: "x.csv", p_file_sha256: "0".repeat(64), p_processor: "X", p_period: "2026-12-01", p_rows: [] });
  check(!!w3.error, "Alpha → calling the import function is rejected");
  const w4 = await alpha.from("profiles").update({ role: "owner" }).neq("id", "00000000-0000-0000-0000-000000000000").select();
  check((w4.data?.length ?? 0) === 0, "Alpha → promoting itself to owner changes nothing");

  const anonClient = createClient(url, anon, { auth: { persistSession: false } });
  const a1 = await anonClient.from("merchants").select("id").limit(1);
  check(!!a1.error || a1.data?.length === 0, "Not signed in → no merchant data");

  console.log(failures ? `\n${failures} CHECK(S) FAILED` : "\nALL ISOLATION CHECKS PASSED");
  process.exit(failures ? 1 : 0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
