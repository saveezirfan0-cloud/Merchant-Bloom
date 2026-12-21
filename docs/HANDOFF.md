# Session handoff: Merchant Bloom CRM

_Last updated 2026-12-21_

## Where things stand

**Repo:** https://github.com/saveezirfan0-cloud/Merchant-Bloom (branch `main`)
**Client:** Vladimir Kaminsky, Merchant Bloom (Upwork). He wants a live demo with synthetic data, in Eastern time.

### Built and tested (all in the repo)
- Next.js 15 + Supabase app. Roles: **owner**, **staff editor**, **ISO partner (read-only)**.
- **ISO isolation in the database (RLS).** A direct link or a raw API call to another partner's record returns nothing.
- **CSV residual import** with flexible headers. Duplicate prevention works at 2 levels: the SHA-256 of the file, and a unique key on (merchant, processor, month).
- **Corrections preserve the original.** `original_amount` is immutable (enforced by trigger), and corrections are append-only with a required reason, author and time.
- **Splits.** Each partner has a default %, and a merchant can override it. The split is snapshotted per line at import.
- **CSV exports** (respect RLS), an **audit log**, and **backup / restore / restore-drill scripts**.
- Dockerfile and docker-compose for self-hosting, plus GitHub Actions for CI (lint/typecheck/build/DB tests). Backups use Supabase's daily backups (no GitHub backup job).
- Synthetic seed: 3 ISO partners, 34 merchants, 6 months of residuals, and sample CSVs in `samples/` for the live demo.
- Docs: `README.md`, `docs/DEPLOYMENT.md`, `docs/SELF_HOSTING.md`, `docs/DEMO_SCRIPT.md`, `docs/CLIENT_ANSWERS.md`, and 15 screenshots in `docs/screenshots/`.

### Verification results (local Supabase stack)
- DB acceptance tests: 60+ checks pass (`npm run test:db`)
- API isolation as each ISO: 10/10 (`npm run verify:isolation`)
- Browser E2E of the client's scenarios: 18/18 (`npm run test:e2e`)
- Backup → restore into empty PG17: data fingerprint matches exactly, and RLS plus immutability still work on the restored copy
- Lint, typecheck and build are clean
- **Not verified:** `docker build`. The sandbox blocked npm inside Docker. The standalone server it runs was verified directly.

### Live Supabase project (2026-12-17)
- **Project:** `merchant-bloom-demo`, ref `mmwwvxpwqoyhuzyqbxnd`, org **The Hospitality Company**, us-east-1
- **URL:** https://mmwwvxpwqoyhuzyqbxnd.supabase.co
- Both migrations applied (`core_schema`, `harden_functions`). Seed loaded: 3 partners, 36 merchants, 12 imports, 212 lines ($136,302.72), 2 corrections. Matches `supabase/seed.sql` exactly.
- Security advisor: only the 5 intended "signed-in users can execute" warnings remain (RLS helpers and `import_residuals`, which checks staff role itself).
- Performance advisor, left for hardening: index `profiles.iso_partner_id`, `residual_corrections.created_by` and `residual_imports.imported_by`; wrap `auth.uid()` in `(select auth.uid())` in `profiles_select`; split `iso_partners_owner_write` into insert/update/delete.
- **Live app:** https://merchant-bloom.vercel.app (Vercel team Skofi, project `merchant-bloom`). Env vars set: Supabase URL, anon key, demo mode.
- Demo logins created (password `BloomDemo!2026`). Against the live site, `verify:isolation` passed 10/10 and the browser walkthrough passed 18/18; the demo data was then reset to the seed.
- `SUPABASE_SERVICE_ROLE_KEY` added in Vercel (Sensitive, Production); owner "Create login" verified live. Supabase Auth: public sign-ups off, Site URL set.

### Security tightening + improvements (branch `security-tightening`, PR open, 2026-12-17)
- New migration `20261217000003_access_tightening.sql` (**not yet applied to the live project**, apply right after merging):
  staff-only `merchant_notes` (the old `merchants.notes` column was readable by ISO users via the API, so it is dropped),
  owner-only ISO/split changes, `house_net` null for ISO users, month close (`period_locks`), void import with reason,
  optional staff MFA enforced in RLS, forced temporary-password change, audit events + rate limiter, least-privilege grants,
  and the performance-advisor fixes.
- App: `/account` (password + TOTP two-factor), `/settings` (owner: require staff MFA, close/reopen months), void button on
  import detail, `/statements` (printable per-ISO statement), residuals pagination, 12-month dashboard trend,
  open-redirect fix on `?next=`, failed sign-in / sign-in / export audit, export + import rate limits,
  deactivating a user also bans their sign-in, CSP + HSTS headers.
- Verified locally: lint, typecheck, build, DB tests (112 checks incl. 44 new). Demo reset script covers the new tables and
  restores the seed exactly. Not run: browser E2E and backup drill (no Docker / live DB in that session).
- Deferred: saved column mappings per processor, multi-level splits, merchant bulk import.

### Saturday demo build (branch `saturday-demo`, PR open, 2026-12-17)
Vladimir's test found that a staff correction changed the residual and payout immediately. Fixed, plus his other asks:
- Migration `20261218000001_approvals_mfa_line_types.sql` (**apply to the live project after merging**, then reset the demo):
  `correction_requests` + `merchant_change_requests` with owner-only `decide_*` RPCs; staff can no longer insert corrections
  or set splits; `require_mfa_all` (MFA for every role incl. ISO, enforced in RLS); `residual_lines.line_type` with the
  duplicate key now *(merchant, processor, month, line type)*.
- App: `/approvals` (badge in nav), propose/approve/reject/withdraw on residual and merchant pages, owner-only exports (403 for
  staff), owner-only merchant delete (only with no residuals), MFA policy Optional / Staff / Everyone, line type column
  everywhere, audit labels for sign-ins and downloads, sample `4_northline_fees_2026-12_multi_line.csv`.
- Backup: Supabase daily backups (decision 2026-12-17: no GitHub backup job; workflow removed). Restore drill = restore
  into a new Supabase project, compare `scripts/backup/manifest.sql`, run `verify:isolation`. Manual `pg_dump` scripts kept
  (restore bug fixed: migration-seeded `app_settings` row collided with the restored one).
- Verified locally against a full Supabase stack: DB tests (3 suites), all E2E checks, backup drill, MFA-for-all in browser + API,
  reset script restores the exact seed.

### V5.3 Waves 1 and 2 (branch `wave-1-2`, PR open, 2026-12-21)
Built at Sav's risk ahead of a signed contract: local only, nothing applied to the live project.
See `docs/V53_WAVES_1_2.md`. DB suites, the original walkthrough, the V5.3 smoke test and the MFA flow all pass on a fresh local reset.
After merge: apply the four `202612200000*`/`20261221000001` migrations to mmwwvxpwqoyhuzyqbxnd, reset the demo with the new seed, then run `npm run demo:users` (adds the referral login and marks owner.demo as designated owner).

### Launch phase and options (branch `launch`, stacked on `wave-1-2`, 2026-12-21)
Nothing is applied to the live project. See `docs/LAUNCH.md`, starting with "Not proven yet".

After both PRs are merged:
1. Apply every migration from `20261220000001` to `20261222000006` in name order to mmwwvxpwqoyhuzyqbxnd only.
2. Set `VAULT_ENCRYPTION_KEY`, `CRON_SECRET` and `NEXT_PUBLIC_SITE_URL` in Vercel, then redeploy.
3. Run `scripts/reset-demo.sql`, `supabase/seed.sql`, `npm run demo:users`, `supabase/seed-launch.sql`.
4. Run `npm run verify:isolation` and `node tests/e2e/launch.mjs` against the result.
5. Set up the 5-minute scheduler.
6. The public `/walkthrough` page still lists these features as not built. Record it again when the client may see them.

### Not done yet
1. **Supabase project.** Decision: create `merchant-bloom-demo` in the hospitality company (THC) org via the dashboard; the Skofi org is at its free limit. Previously: The Skofi org was at its free-plan limit, so **"The Edit" was paused** to free a slot (restore it from the dashboard when needed). Pausing may not have been enough: the retry still reported the limit while the pause was in progress.
2. **Vercel project.** Creating a project in the Skofi team (`skofi1`) was refused with a 403 for the connector. Import the repo manually: Vercel → Skofi → Add New → Project.
3. **Client reply.** Before replying, fix the cost quote (Supabase Pro ≈ $25/mo; Vercel Hobby is non-commercial, so Pro ≈ $20 → ≈ $45/mo). Also decide whether $350 really covers this scope.

### Do NOT
- Apply this migration to **skofi-portal**. It's the live business DB, and the migration conflicts with its `audit_log` and `touch_updated_at()` and would change grants on every table.
- Use the "Al Das" Supabase/Vercel org. It belongs to another client.

---

## Prompts for Claude Code

Shared context for every prompt below:
- Repo: saveezirfan0-cloud/Merchant-Bloom (`main`).
- Live demo: https://merchant-bloom.vercel.app, served by Vercel project `merchant-bloom` in team Skofi.
- Supabase: project `merchant-bloom-demo`, ref `mmwwvxpwqoyhuzyqbxnd`, org "The Hospitality Company".
- Demo logins use password `BloomDemo!2026`: `owner.demo@`, `staff.demo@`, `iso.alpha.demo@` and `iso.beta.demo@example.com`.

### 1. Security and access tightening (do this first)
```
Read README.md, docs/HANDOFF.md, docs/CLIENT_ANSWERS.md, supabase/migrations/*, tests/db/*,
tests/e2e/walkthrough.mjs and scripts/verify-isolation.ts before changing anything.

CLIENT REQUIREMENTS (must stay true and tested after every change):
1. Two+ read-only ISO partners; each sees ONLY its own merchants and residuals, including via a
   direct link, the REST API (/rest/v1), RPC, CSV export or query-string tricks.
2. Roles: owner (everything), staff editor (merchants, imports, corrections, exports), ISO (read-only).
3. CSV residual import with ISO splits; re-importing the same file or a re-exported copy never duplicates.
4. Corrections never overwrite the original amount; who/when/why history is kept.
5. Export; tested independent backup + restore; self-hostable with no dependency on our accounts.

RULES
- Only touch Supabase project mmwwvxpwqoyhuzyqbxnd and Vercel project merchant-bloom (team Skofi).
  Never touch skofi-portal, other THC projects, or the "Al Das" org.
- DB changes = NEW numbered migrations only. Per change: migration → tests in tests/db (and
  tests/e2e for UI) → `npm run lint && npm run typecheck && npm run build && npm run test:db`
  locally → apply live via the Supabase connector → get_advisors (security + performance) →
  `npm run verify:isolation` and `BASE_URL=https://merchant-bloom.vercel.app npm run test:e2e`
  → reset demo data afterwards (delete only rows created after a recorded timestamp, with
  session_replication_role = replica, or scripts/reset-demo.sql + supabase/seed.sql).
- Never print, commit or ask me to paste secrets. Demo data stays synthetic.

PHASE 1: AUDIT. Report the findings to me ranked by severity and STOP for approval.
Attack each requirement as a signed-in ISO user holding only the anon key and its own JWT:
- Column leaks to ISO via /rest/v1: merchants.notes, split_pct_override, contact fields;
  residuals_view.house_net; iso_partners fields; residual_imports; audit_log. The UI hides some;
  the API may not. Decide what ISO may see and enforce it in the DB (ISO-only security_invoker
  views or column grants), not the UI. Check if the merchant page shows internal notes to ISO.
- Everything reachable by `anon` and `authenticated` through PostgREST; does ISO need direct
  table SELECT at all or only narrow views?
- Server actions and /api/export/*: role re-checked server-side, zod validation, no trust in
  hidden fields or query params for scope.
- Service-role (admin) client: only owner user-management, caller role checked first.
- Open redirect via /login?next=, CSRF on server actions, CSV/formula injection, import file
  size/type/row limits, error messages leaking internals.
- Auth: password strength, leaked-password protection, session lifetime, rate limits.

PHASE 2: TIGHTEN (after I approve)
- ISO-safe read layer (restricted views/columns), revoke unneeded direct table access; DB tests
  proving each blocked column/table is denied for ISO but works for staff/owner.
- Least privilege: only owner changes roles, partners, partner splits, a merchant's ISO
  assignment or split override (all audited); nobody deletes financial records.
- TOTP MFA required for owner/staff (check AAL in middleware). Replace temporary-password user
  creation with email invite + forced password set.
- Deactivating a user cuts access immediately (test it with a live session).
- Audit sign-ins, failed sign-ins, exports (who, filters, row count) and role changes in the
  append-only audit_log; ISO never sees audit data.
- Rate-limit login, import and export per user + IP; cap import rows and file size.
- Headers: nonce-based CSP, HSTS, frame-ancestors none, Referrer-Policy, Permissions-Policy.
- Period close: owner locks a month; DB refuses imports/corrections into it; later fixes are
  adjustment lines referencing the original.
- Performance advisor fixes: indexes on profiles.iso_partner_id, residual_corrections.created_by,
  residual_imports.imported_by; (select auth.uid()) in policies; split iso_partners_owner_write.
- Backups: Supabase daily backups on Pro (consider PITR); monthly restore drill into a new project, encrypt any manual dumps at rest,
  retention policy, monthly scheduled restore drill that fails loudly; document restore time.

DELIVERABLES: small commits per item; update README, docs/SELF_HOSTING.md, docs/DEMO_SCRIPT.md and
docs/HANDOFF.md; final report listing each change, the threat it closes, test evidence and
advisor results, and anything still open.
```

### 2. Product improvements (after prompt 1 is green)
```
Read docs/HANDOFF.md. Keep every rule and client requirement from the security prompt in that
file. Access stays enforced in Postgres RLS, history stays append-only, and every feature gets
DB and E2E tests. Run the full check cycle and reset the demo data after each feature.
Plan all of the features below first and confirm the plan with me before building.
1. Per-ISO monthly statement page + PDF: original vs corrected amounts with reasons, ISO payout,
   period totals. ISO users can only generate their own.
2. Saved per-processor column mappings with a preview/confirm step before an import commits.
3. Void an import (owner only): lines hidden from totals, never deleted, fully audited.
4. Dashboard: month-over-month trend per ISO, top merchants, unassigned MIDs needing action.
5. Search, filters and pagination on merchants and residuals; exports respect the filters.
6. Multi-level splits (agents/sub-ISOs under an ISO), snapshotted at import.
7. Merchant bulk import/update from CSV with the same duplicate protection.
8. Accessibility pass (keyboard, labels, contrast) and mobile layout check.
Update docs/DEMO_SCRIPT.md so the demo shows the new features.
```

### 3. Reset the demo before a client call
```
Reset the Merchant Bloom live demo (Supabase ref mmwwvxpwqoyhuzyqbxnd only) to its seeded state:
3 partners, 36 merchants, 12 imports, 212 residual lines totalling $136,302.72, 2 corrections,
4 demo logins. Remove anything added since seeding (imports, lines, corrections, merchants,
extra users, audit rows) inside one transaction with session_replication_role = replica, then
re-run supabase/seed.sql if anything is missing. Verify the counts above, run
`npm run verify:isolation`, and confirm https://merchant-bloom.vercel.app/login loads.
Do not touch any other project.
```

### 4. Handover to the client's own server (after he signs)
```
Read docs/SELF_HOSTING.md and docs/HANDOFF.md. Prepare a clean handover of Merchant Bloom to
the client's own infrastructure:
- Verify `docker build` and `docker compose up` on a clean Linux machine (Postgres + Supabase
  self-hosted or Supabase Cloud on THEIR account), and fix anything that fails. Update
  docs/SELF_HOSTING.md with exact steps, required env vars and the minimum server size.
- Production mode: NEXT_PUBLIC_DEMO_MODE off, demo users and synthetic data removed, owner
  bootstrap documented, sign-ups off, MFA on.
- Move secrets to their accounts. Nothing may depend on our Vercel/Supabase/GitHub accounts.
- Run backup → restore drill on their environment and record the restore time.
- Write docs/HANDOVER_CHECKLIST.md (accounts to create, keys to rotate, DNS, backups, who to call)
  and a one-page admin guide for the owner (add users, assign ISOs, import, correct, export).
```
