# Session handoff: Merchant Bloom CRM

_Last updated 2026-12-17_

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
- Dockerfile and docker-compose for self-hosting, plus GitHub Actions for CI (lint/typecheck/build/DB tests) and a nightly backup.
- Synthetic seed: 3 ISO partners, 34 merchants, 6 months of residuals, and sample CSVs in `samples/` for the live demo.
- Docs: `README.md`, `docs/DEPLOYMENT.md`, `docs/SELF_HOSTING.md`, `docs/DEMO_SCRIPT.md`, `docs/CLIENT_ANSWERS.md`, and 15 screenshots in `docs/screenshots/`.

### Verification results (local Supabase stack)
- DB acceptance tests: 60+ checks pass (`npm run test:db`)
- API isolation as each ISO: 10/10 (`npm run verify:isolation`)
- Browser E2E of the client's scenarios: 18/18 (`npm run test:e2e`)
- Backup → restore into empty PG17: data fingerprint matches exactly, and RLS plus immutability still work on the restored copy
- Lint, typecheck and build are clean
- **Not verified:** `docker build`. The sandbox blocked npm inside Docker. The standalone server it runs was verified directly.

### Not done yet
1. **Supabase project.** `merchant-bloom-demo` hasn't been created. The Skofi org was at its free-plan limit, so **"The Edit" was paused** to free a slot (restore it from the dashboard when needed). Pausing may not have been enough: the retry still reported the limit while the pause was in progress.
2. **Vercel project.** Creating a project in the Skofi team (`skofi1`) was refused with a 403 for the connector. Import the repo manually: Vercel → Skofi → Add New → Project.
3. **Client reply.** Before replying, fix the cost quote (Supabase Pro ≈ $25/mo; Vercel Hobby is non-commercial, so Pro ≈ $20 → ≈ $45/mo). Also decide whether $350 really covers this scope.

### Do NOT
- Apply this migration to **skofi-portal**. It's the live business DB, and the migration conflicts with its `audit_log` and `touch_updated_at()` and would change grants on every table.
- Use the "Al Das" Supabase/Vercel org. It belongs to another client.

---

## Prompts for Claude Code

Run these in a Claude Code session with this repo, the Supabase connector (Skofi org) and the Vercel connector (Skofi team).

### 1. Finish deployment
```
Read docs/HANDOFF.md and README.md in this repo first.
Goal: get the Merchant Bloom demo live.
1. In the Supabase "Skofi" org, check whether the project "merchant-bloom-demo" exists. If not, create it in us-east-1
   (if the free-plan limit blocks it, stop and ask me — never pause or touch "skofi-portal").
2. Wait for ACTIVE_HEALTHY, then apply supabase/migrations/20261217000001_core_schema.sql as a migration,
   then run supabase/seed.sql. Run get_advisors (security) and report anything flagged.
3. Tell me to set: Auth → disable "Allow new users to sign up", and give me the anon + service_role keys location.
4. Once I've put the keys in .env.local, run `npm run demo:users` and `npm run verify:isolation` against the new project.
5. In the Vercel "Skofi" team, link the GitHub repo saveezirfan0-cloud/Merchant-Bloom (project "merchant-bloom") — if the
   connector gets a 403, tell me to import it manually — and set env vars NEXT_PUBLIC_SUPABASE_URL,
   NEXT_PUBLIC_SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY (sensitive), NEXT_PUBLIC_DEMO_MODE=true. Deploy and
   check the runtime logs; then set the Supabase Auth Site URL to the deployment URL.
6. Smoke-test the live URL with the E2E script: BASE_URL=<url> npm run test:e2e (install playwright as a dev dependency
   first). Report pass/fail per check. Then reset demo data with scripts/reset-demo.sql + supabase/seed.sql.
```

### 2. Draft the client reply
```
Using docs/CLIENT_ANSWERS.md and the live demo URL, draft my Upwork reply to Vladimir: confirm what the pilot
includes (two read-only ISO accounts with database-level isolation, staff editor, owner, CSV residual import and
splits, duplicate prevention, original-preserving corrections, export, tested independent backup restore),
an itemised monthly cost table using CURRENT Supabase and Vercel pricing (look it up), a clear yes on running app +
database on their own server, source code + usage rights, and two demo slots between 3:30–5:00 PM Eastern on
the next two weekdays. Price and timeline: leave placeholders [PRICE] [TIMELINE] for me. Keep it under 250 words.
```

### 3. Phase 2 features (after the client signs)
```
Read docs/HANDOFF.md. Plan, then implement, keeping the existing patterns: all access rules in Postgres RLS,
append-only history, server actions using the user's session client, tests added to tests/db and tests/e2e.
Features, in order — confirm the plan with me before step 3:
1. Password reset + email invite flow for new users (Supabase Auth), and optional TOTP MFA for owner/staff.
2. Per-ISO monthly statement: printable page + PDF download, showing original vs corrected amounts with reasons.
3. Period close: owner can lock a month; after lock, imports/corrections for that month are refused by the DB
   (corrections then go to the current open month as an adjustment line referencing the original).
4. Saved processor import profiles (column mapping per processor) with a preview step before committing an import.
5. Multi-level splits: agents/sub-ISOs under an ISO, with split chains snapshotted at import.
6. Merchant bulk import/update from CSV, with the same duplicate protections.
Run npm run lint, typecheck, build, test:db after each feature; update README and docs.
```

### 4. Production hardening (before real data)
```
Read docs/HANDOFF.md. Prepare Merchant Bloom for production data:
- Run Supabase security + performance advisors and fix findings (add missing indexes on FKs used by RLS).
- Rate-limit login and import endpoints; add Content-Security-Policy headers.
- Turn NEXT_PUBLIC_DEMO_MODE off, remove demo users, document owner bootstrap.
- Enable the nightly backup workflow (BACKUP_DATABASE_URL secret) and run backup:test-restore against it; document
  restore time.
- Verify `docker build` + docker-compose on a clean machine and update docs/SELF_HOSTING.md with exact steps.
```
