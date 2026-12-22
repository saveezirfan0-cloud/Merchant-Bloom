# Merchant Bloom CRM

Merchant / ISO-partner / residuals CRM. Built with Next.js 15 and Supabase (PostgreSQL + Auth). Deploys to Vercel, or runs entirely on your own server.

**All demo data is synthetic.** No real merchants, people or MIDs are included.

## What it does

| Requirement | How it is built | Proven by |
|---|---|---|
| Two read-only ISO partners each see **only their own merchants**, even when they open a direct link to another partner's record or call the API directly | PostgreSQL **Row Level Security** on every table. The web app queries the database *as the signed-in user*, so the database itself filters rows, not the UI. | `npm run test:db`, `npm run verify:isolation`, `npm run test:e2e` |
| Roles: **Owner**, **Staff editor**, **ISO partner (read-only)** | `profiles.role`, checked in RLS policies. Roles can only be granted by an owner or the server (never self-assigned at signup). | DB tests |
| **CSV residual import** with flexible column mapping | Server parses the CSV, then one atomic database function (`import_residuals`) inserts it | E2E |
| **Duplicate prevention** (importing the same file twice) | ① SHA-256 fingerprint of each file, stored with a unique constraint, so the same file is refused. ② Rows are matched by the processor's line ID, or by grouped counts when there is none, so a reordered copy adds 0 rows and a changed amount is staged for review, never overwritten. ③ A file whose column names change is held until the owner approves the new layout (V5.3). | DB + E2E tests |
| **Corrections that never overwrite the original** | `residual_lines.original_amount` is immutable (a DB trigger blocks UPDATE/DELETE, even for admins). Corrections are append-only rows with a required reason; the server sets `previous_amount`, the author and the time. | DB + E2E tests |
| **Staff propose, owner approves** | Staff can only *propose* a correction or an ISO/split change (`correction_requests`, `merchant_change_requests`). Nothing changes the residual, payout or split until the owner approves on `/approvals`; rejecting needs a reason. Only the owner can write a correction or change a split, enforced by RLS and triggers. Proposer and approver are both recorded. | `tests/db/30_approvals_mfa_line_types.sql`, E2E |
| **Splits** | Each ISO has a default split %, and each merchant can override it. The split is snapshotted on every residual line at import, so changing a split never silently rewrites past statements. Payout = current amount × split. | DB tests |
| **Export** | CSV export of residuals and merchants. **Full exports are owner-only** (staff get 403); an ISO can export only its own rows (RLS). Every export is logged. | E2E |
| **Audit log** | Triggers record every change (who, when, before/after). Append-only. | DB tests |
| **Daily backup + tested restore** | Supabase's automatic daily backups (Pro plan; point-in-time recovery as an add-on). Restore drill: restore a backup into a **new, empty Supabase project**, then check the data fingerprint (`scripts/backup/manifest.sql`) matches and partner isolation still holds (`npm run verify:isolation`). `scripts/backup/` also gives a manual `pg_dump` copy you can keep outside Supabase. | `docs/DEPLOYMENT.md` § Backups, `npm run backup:test-restore` |
| **Least privilege inside roles** | Only the **owner** can move a merchant to another ISO or change a split (DB trigger + server check). Staff internal notes live in a separate staff-only table. House net is returned as `null` to ISO users by the database, not just hidden in the UI. | `tests/db/20_access_tightening.sql` |
| **Month close & void** | The owner can close a month: imports, corrections and voids for it are then refused by the database. A wrong import can be **voided** with a reason: lines are flagged, never deleted, drop out of totals, and the corrected file can be imported. | DB tests |
| **Account security** | TOTP two-factor; the owner can require it for owner/staff or for **everyone including ISO partners** (enforced in RLS via the JWT `aal` claim: a session without a verified code reads nothing). New logins must replace their temporary password. Deactivating a user also blocks their sign-in. Sign-ins, failed sign-ins and exports are audited; exports and imports are rate-limited. CSP, HSTS and frame blocking headers. | DB tests |
| **Partner statements** | Printable per-ISO monthly statement (print → PDF) with corrections and reasons listed. | `/statements` |
| **Tutorial video** | A narrated walkthrough opens the first time each user signs in (team tour for owner/staff, partner tour for ISO users), with captions. Reopen it from *Watch the tutorial* in the sidebar. Rebuild the videos after UI changes with `scripts/tutorial/record-tutorial.mjs` (Playwright + Piper TTS + ffmpeg, against seeded demo data). | `public/tutorial/`, E2E |
| **Public product walkthrough** | A 6-minute narrated video at `/walkthrough` (no sign-in, synthetic data only), with chapters and captions: a new merchant from Pending to Active, staff proposals, owner approval/rejection, imports, reporting, permissions, and what is not built. Linked from the sign-in page. Rebuild with `scripts/tutorial/record-walkthrough.mjs` on a freshly reset local database. | `/walkthrough`, `public/walkthrough/`, E2E |
| **Self-hosting** | Dockerfile (Next.js standalone) and docker-compose. The database is plain PostgreSQL migrations that run on Supabase Cloud or the open-source self-hosted Supabase. | `docker build` |

## Project layout

```
supabase/migrations/   Schema, RLS policies, triggers, import function (the security lives here)
supabase/seed.sql      Synthetic demo data (generated — see scripts/generate-demo-data.ts)
src/app/(app)/         Dashboard, merchants, residuals, imports, partners, users, audit
src/app/api/export/    CSV exports
src/lib/               Supabase clients, auth/role helpers, CSV parser
samples/               CSVs for the live demo (fresh month, re-export, file with errors)
scripts/               Demo users, isolation check, backup/restore
tests/db/              SQL acceptance tests (400+ checks)
tests/e2e/             Browser walkthrough of the client's acceptance tests (+ screenshots)
docs/                  Deployment, self-hosting, demo script, client Q&A
```

## Quick start (local)

Requires Node 20+ and Docker.

```bash
npm install
npx supabase start          # local Postgres + Auth + API (applies migrations + seed)
cp .env.example .env.local  # fill in the URL/keys printed by `supabase start`
npm run demo:users          # creates the 7 demo logins
psql "$DATABASE_URL" -f supabase/seed-launch.sql   # demo cases, agreements and tasks (after demo:users)
psql "$DATABASE_URL" -f supabase/seed-v66.sql      # demo applications, devices, rates and packages (last)
npm run dev                 # http://localhost:3000
```

Demo logins (password `BloomDemo!2026`, or set `DEMO_PASSWORD`):

| Role | Email |
|---|---|
| Owner | owner.demo@example.com |
| Staff editor | staff.demo@example.com |
| ISO partner Alpha (read-only) | iso.alpha.demo@example.com |
| ISO partner Beta (read-only) | iso.beta.demo@example.com |
| Referral partner | referral.demo@example.com |
| Accountant (export only) | cpa.demo@example.com |
| Merchant (own account only) | merchant.demo@example.com |

## Deploy (Supabase Cloud + Vercel)

See **[docs/DEPLOYMENT.md](docs/DEPLOYMENT.md)**. In short: create a Supabase project → run the migrations + seed → disable public signups → `npm run demo:users` → import the repo into Vercel and set the environment variables.

## V5.3 (Waves 1 and 2)

The processor registry, private providers, lead pipeline, referral partners, exception queue, split rules, deposits, partner statements, simulated payouts, pricing and the restore check are described in [`docs/V53_WAVES_1_2.md`](docs/V53_WAVES_1_2.md).

## Launch phase and options

Signing and vault, support cases, owner profit, migration, contract checks, portals and the priced options are described in [`docs/LAUNCH.md`](docs/LAUNCH.md), with the acceptance map, runbook and go-live list. Start with its "Not proven yet" section.

## Tests

```bash
npm run test:db            # SQL acceptance tests against a throwaway database (needs a Postgres superuser via PG* env vars)
npm run verify:isolation   # signs in as each ISO via the public API and tries to read the other's data
npm run test:e2e           # browser walkthrough (app running + fresh seed); writes docs/screenshots/
npm run test:e2e:v53       # V5.3 screens per role, TIER pricing in the browser
node tests/e2e/launch.mjs  # Launch screens for all six roles (set CRON_SECRET)
npm run backup:test-restore
```

## Security model, in one paragraph

The browser only ever holds the public anon key and the user's session. Every query from the app goes to PostgreSQL *as that user*, and RLS policies decide what rows exist for them: ISO users match only rows where `iso_partner_id = their partner`, and they have no write policies at all. Mutations go through server actions that re-check the role, and the database enforces the same rules independently. The service-role key is used server-side only for creating logins (owner-only screen) and is never sent to the browser. Residual originals, corrections, imports and the audit log are protected by triggers that even an administrator's SQL session cannot bypass accidentally.
