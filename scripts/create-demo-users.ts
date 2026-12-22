/**
 * Creates (or resets) the demo logins used in the walkthrough. The owner demo
 * login is the designated owner (private providers need it plus two-factor).
 *   npm run demo:users
 * Needs NEXT_PUBLIC_SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY in .env.local.
 * Password: DEMO_PASSWORD env var, default "BloomDemo!2026".
 */
import { config } from "dotenv";
import { createClient } from "@supabase/supabase-js";

config({ path: ".env.local" });
config();

const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
if (!url || !serviceKey) {
  console.error("Set NEXT_PUBLIC_SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY in .env.local first.");
  process.exit(1);
}
const password = process.env.DEMO_PASSWORD || "BloomDemo!2026";
const admin = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });

const users = [
  { email: "owner.demo@example.com", role: "owner", full_name: "Olivia Owner (demo)" },
  { email: "staff.demo@example.com", role: "staff", full_name: "Sam Staff (demo)" },
  { email: "iso.alpha.demo@example.com", role: "iso", iso_partner_code: "ALPHA", full_name: "Alex Alpha (demo ISO)" },
  { email: "iso.beta.demo@example.com", role: "iso", iso_partner_code: "BETA", full_name: "Bailey Beta (demo ISO)" },
  { email: "referral.demo@example.com", role: "referral", referral_partner_code: "RIVER", full_name: "Riley River (demo referral)" },
  { email: "cpa.demo@example.com", role: "cpa", full_name: "Casey Ledger (demo accountant)" },
  { email: "merchant.demo@example.com", role: "merchant", merchant: "Meadow Coffee House", full_name: "Morgan Meadow (demo merchant)" },
] as const;

async function main() {
  const { data: referrals, error: rErr } = await admin.from("referral_partners").select("id, code");
  if (rErr) throw rErr;
  const { data: partners, error: pErr } = await admin.from("iso_partners").select("id, code");
  if (pErr) throw pErr;
  if (!partners?.length) throw new Error("No ISO partners found — run the migrations and supabase/seed.sql first.");

  const { data: shop } = await admin.from("merchants").select("id").eq("dba_name", "Meadow Coffee House").maybeSingle();

  const existing = new Map<string, string>();
  for (let page = 1; ; page++) {
    const { data, error } = await admin.auth.admin.listUsers({ page, perPage: 1000 });
    if (error) throw error;
    data.users.forEach((u) => u.email && existing.set(u.email.toLowerCase(), u.id));
    if (data.users.length < 1000) break;
  }

  for (const u of users) {
    const app_metadata = {
      role: u.role, full_name: u.full_name,
      ...("iso_partner_code" in u ? { iso_partner_code: u.iso_partner_code } : {}),
      ...("merchant" in u ? { merchant_id: shop?.id } : {}),
      ...("referral_partner_code" in u ? { referral_partner_code: u.referral_partner_code } : {}),
    };
    let id = existing.get(u.email);
    if (id) {
      const { error } = await admin.auth.admin.updateUserById(id, { password, app_metadata, email_confirm: true });
      if (error) throw error;
    } else {
      const { data, error } = await admin.auth.admin.createUser({ email: u.email, password, email_confirm: true, app_metadata });
      if (error) throw error;
      id = data.user.id;
    }
    const iso_partner_id = "iso_partner_code" in u ? partners.find((p) => p.code === u.iso_partner_code)?.id ?? null : null;
    const referral_partner_id = "referral_partner_code" in u ? referrals?.find((p) => p.code === u.referral_partner_code)?.id ?? null : null;
    const { error: profErr } = await admin.from("profiles").upsert({
      id, email: u.email, full_name: u.full_name, role: u.role, iso_partner_id, referral_partner_id, merchant_id: "merchant" in u ? shop?.id ?? null : null, active: true,
      is_designated_owner: u.email === "owner.demo@example.com",
    });
    if (profErr) throw profErr;
    if (u.role === "staff") {
      const { data: grants } = await admin.rpc("standard_grants");
      const { error } = await admin.rpc("set_module_grants", { p_profile: id, p_grants: grants, p_reason: "Demo login" });
      if (error) throw error;
    }
    console.log(`✓ ${u.role.padEnd(8)} ${u.email}`);
  }
  console.log(`\nDemo password for all accounts: ${password}`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
